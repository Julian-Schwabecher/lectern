// Attach a PDF or PowerPoint deck to one recording. The files sit beside the audio
// (`lecture.slides/` and `lecture.slides.json`) so the transcriber can use them as
// context for that lecture: slide markers, and hints for the accurate pass.
import Cocoa
import UniformTypeIdentifiers

let slideDeckMaxBytes = 15 * 1024 * 1024
let slideDeckExts: Set<String> = ["pdf", "pptx"]

func slidesSidecar(for anchor: URL) -> URL {
    anchor.deletingPathExtension().appendingPathExtension("slides.json")
}

func slidesFolder(for anchor: URL) -> URL {
    anchor.deletingLastPathComponent().appendingPathComponent(anchor.deletingPathExtension().lastPathComponent + ".slides")
}

func isSlideDeck(_ url: URL) -> Bool {
    slideDeckExts.contains(url.pathExtension.lowercased())
}

func attachedSlideNames(beside anchor: URL) -> [String] {
    let url = slidesSidecar(for: anchor)
    guard let data = try? Data(contentsOf: url),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let files = obj["files"] as? [[String: Any]] else { return [] }
    return files.compactMap { item in
        let name = (item["name"] as? String ?? item["stored"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
}

func attachedSlideFiles(beside anchor: URL) -> [URL] {
    let folder = slidesFolder(for: anchor)
    let url = slidesSidecar(for: anchor)
    guard let data = try? Data(contentsOf: url),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let files = obj["files"] as? [[String: Any]] else { return [] }
    return files.compactMap { item in
        let stored = (item["stored"] as? String ?? item["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stored.isEmpty, !stored.contains("/") else { return nil }
        let file = folder.appendingPathComponent(stored)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }
}

func slideAnchor(audio: URL?, transcript: URL) -> URL {
    if let audio, FileManager.default.fileExists(atPath: audio.path) { return audio }
    return transcript
}

func lectureSlideAnchor(_ lecture: PipelineStatus.Lecture) -> URL {
    let d = (try? JSONSerialization.jsonObject(with: Data(contentsOf: lecture.json))) as? [String: Any] ?? [:]
    return slideAnchor(audio: lecture.audio ?? audioURL(from: d), transcript: lecture.json)
}

private func uniqueStoredName(_ name: String, used: Set<String>) -> String {
    var candidate = name
    var n = 2
    let stem = URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent
    let ext = URL(fileURLWithPath: name).pathExtension
    while used.contains(candidate.lowercased()) {
        candidate = ext.isEmpty ? "\(stem)-\(n)" : "\(stem)-\(n).\(ext)"
        n += 1
    }
    return candidate
}

/// Copy PDF or PPTX files beside `anchor` and rewrite the sidecar. Returns an error message, or nil on success.
func attachSlideDecks(_ urls: [URL], beside anchor: URL) -> String? {
    let fm = FileManager.default
    let folder = slidesFolder(for: anchor)
    do {
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    } catch {
        return error.localizedDescription
    }
    var files: [[String: String]] = []
    if let data = try? Data(contentsOf: slidesSidecar(for: anchor)),
       let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       let existing = obj["files"] as? [[String: Any]] {
        for item in existing {
            let stored = item["stored"] as? String ?? ""
            let name = item["name"] as? String ?? stored
            if !stored.isEmpty { files.append(["name": name, "stored": stored]) }
        }
    }
    var used = Set(files.map { $0["stored"]!.lowercased() })
    var attached = 0
    for url in urls {
        let ext = url.pathExtension.lowercased()
        guard slideDeckExts.contains(ext) else {
            return "\(url.lastPathComponent) is not a PDF or PowerPoint file."
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size > slideDeckMaxBytes {
            return "\(url.lastPathComponent) is larger than 15 MB."
        }
        if size == 0 && !fm.fileExists(atPath: url.path) {
            return "Couldn't read \(url.lastPathComponent)."
        }
        let original = url.lastPathComponent
        if files.contains(where: { $0["name"]?.caseInsensitiveCompare(original) == .orderedSame }) {
            attached += 1
            continue
        }
        let stored = uniqueStoredName(original, used: used)
        used.insert(stored.lowercased())
        let dest = folder.appendingPathComponent(stored)
        do {
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.copyItem(at: url, to: dest)
        } catch {
            return "Couldn't copy \(original): \(error.localizedDescription)"
        }
        files.append(["name": original, "stored": stored])
        attached += 1
    }
    if attached == 0 { return "No slide decks were added." }
    return writeSlidesSidecar(files, beside: anchor)
}

func writeSlidesSidecar(_ files: [[String: String]], beside anchor: URL) -> String? {
    let payload: [String: Any] = ["files": files]
    guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else {
        return "Couldn't write the slides list."
    }
    do {
        try data.write(to: slidesSidecar(for: anchor), options: .atomic)
        return nil
    } catch {
        return error.localizedDescription
    }
}

func removeSlideDecks(beside anchor: URL) {
    try? FileManager.default.removeItem(at: slidesSidecar(for: anchor))
    try? FileManager.default.removeItem(at: slidesFolder(for: anchor))
}

/// False when they did not all get there. They are then still where they were.
@discardableResult
func moveSlideDecks(from src: URL, to dest: URL) -> Bool {
    let fm = FileManager.default
    var all = true
    for (from, to) in [(slidesSidecar(for: src), slidesSidecar(for: dest)),
                       (slidesFolder(for: src), slidesFolder(for: dest))] {
        guard fm.fileExists(atPath: from.path) else { continue }
        try? fm.removeItem(at: to)
        do { try fm.moveItem(at: from, to: to) } catch {
            all = false
            if fm.fileExists(atPath: from.path) { try? fm.removeItem(at: to) }   // half a deck
        }
    }
    return all
}

func chooseSlideDecks() -> [URL] {
    let panel = NSOpenPanel()
    panel.title = "Add slides"
    panel.message = "PDF or PowerPoint for this recording. Lectern uses the deck as extra context for this lecture."
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = true
    panel.allowedContentTypes = [.pdf, UTType(filenameExtension: "pptx")].compactMap { $0 }
    NSApp.activate(ignoringOtherApps: true)
    guard panel.runModal() == .OK else { return [] }
    return panel.urls
}

func refreshLectureSlides(_ json: URL) -> (ok: Bool, error: String) {
    guard let py = pipelinePython() else { return (false, noPythonYet) }
    guard FileManager.default.fileExists(atPath: script.path) else {
        return (false, "transcribe_meetings.py is missing")
    }
    let p = Process(), err = Pipe()
    p.executableURL = URL(fileURLWithPath: py)
    p.arguments = [script.path, "--slides", json.path]
    var e = env
    e["MEETINGS_DIR"] = meetingsDir.path
    e["PATH"] = pipelinePATH()
    p.environment = e
    p.standardOutput = FileHandle.nullDevice
    p.standardError = err
    do { try p.run() } catch { return (false, error.localizedDescription) }
    p.waitUntilExit()
    if p.terminationStatus != 0 {
        let errText = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (false, errText.isEmpty ? "Could not refresh slide markers." : errText)
    }
    return (true, "")
}

func pdftotextInstalled() -> Bool {
    for p in ["/opt/homebrew/bin/pdftotext", "/usr/local/bin/pdftotext"] {
        if FileManager.default.isExecutableFile(atPath: p) { return true }
    }
    return false
}

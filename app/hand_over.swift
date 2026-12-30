// Hand Over Lectures: a class's transcripts in one text file, for the study tools students already use (Gemini Notebook,
// ChatGPT, Claude). Lectern makes the file and nothing else: it signs in nowhere and sends nothing. The transcripts are
// read as they are saved, so what somebody changed in one comes along, and they are never written to.
import Cocoa
import UniformTypeIdentifiers

// MARK: the text

/// A file for a study tool. Always .txt: every one of the tools names that type on its help page, and Claude's does not name .md.
struct HandOverFile {
    var name: String
    let text: String
    let words: Int
}

/// A recording of the class with or without a transcript. Those without one are listed too, with the reason.
struct HandOverRow {
    /// The lecture's own id, which stays when Lectern renames it. The path of the file where there is none.
    let id: String
    let file: String
    let title: String
    let when: String
    let day: Date?
    /// Nil for a recording that is not transcribed.
    var lecture: PipelineStatus.Lecture?
    var imported = false        // from another app: no draft, and no final version follows
    /// The accurate pass may still correct it.
    var isDraft: Bool { lecture?.isFinal == false && !imported }
    var second = false          // another recording of a lecture that is listed too
    var problem = ""            // why there is no transcript
}

enum HandOver {
    /// Gemini Notebook takes 500,000 words in one source. It may count otherwise than Lectern, so a file stays well below.
    static let mostWords = 400_000
    static let guide = URL(string: "https://julian-schwabecher.github.io/lectern/guide/study-tools.html")!

    // MARK: what a lecture says

    /// The transcript without the facts at its top. The .md counts, however somebody edited it. The JSON speaks only where
    /// the .md is not there or has no words. Nil when there are none, or the .md can't be read: its corrections would be lost.
    static func body(of lecture: PipelineStatus.Lecture) -> String? {
        guard FileManager.default.fileExists(atPath: lecture.transcript.path) else { return turns(lecture.json) }
        guard let data = try? Data(contentsOf: lecture.transcript) else { return nil }
        let wide = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        let md = (wide ? String(data: data, encoding: .utf16) : nil) ?? String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
        guard !md.contains("\0") else { return nil }
        return spoken(md) ?? turns(lecture.json)
    }

    /// The lines lecture_files in transcribe_meetings.py writes over the transcript.
    private static let facts = try! NSRegularExpression(pattern: #"^\s*- (Recorded file: `|Length: \d|Audio quality: (good|fair|poor)|Left out: \d|Speakers \(\d|Fast draft \(|Accurate pass \(|Imported text; |Second recording of this lecture; |\*\*.+\*\* \(.* talking\) — first said: )"#)
    private static func isFact(_ line: String) -> Bool { facts.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil }

    /// Only what Lectern put at the top goes, so a line of their own there stays, also when the --- under it is gone.
    static func spoken(_ md: String) -> String? {
        var lines = md.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\u{feff}", with: "").components(separatedBy: "\n")
        func rule(_ line: String) -> Bool { line.trimmingCharacters(in: .whitespaces) == "---" }
        // Properties, as Obsidian puts them before everything else.
        if let first = lines.first, rule(first), let end = lines.dropFirst().firstIndex(where: rule),
           lines[1..<end].allSatisfy({ $0.range(of: #"^(\s.*|- .*|[\w -]+:.*)$"#, options: .regularExpression) != nil }) { lines.removeFirst(end + 1) }
        var kept: [String] = [], titled = false, i = 0
        while i < lines.count {
            let line = lines[i]
            // The transcript starts here.
            if line.range(of: #"^\*\*.+?\*\* \[\d"#, options: .regularExpression) != nil { break }
            i += 1
            if rule(line) { break }
            if !titled, line.hasPrefix("# ") { titled = true; continue }
            if !isFact(line) { kept.append(line) }
        }
        let body = [kept.joined(separator: "\n"), lines[i...].joined(separator: "\n")].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        return body.isEmpty ? nil : body
    }

    /// The same lines as in the .md, for a lecture that has only its JSON.
    private static func turns(_ json: URL) -> String? {
        guard let d = transcriptJSON(json, without: ["words", "math_spans", "all_turns"]) else { return nil }
        var headings: [Int: String] = [:], slides: [Int: String] = [:]
        for c in d["chapters"] as? [[String: Any]] ?? [] { if let i = c["turn"] as? Int, let h = c["heading"] as? String { headings[i] = h } }
        for s in d["slides"] as? [[String: Any]] ?? [] { if let i = s["turn"] as? Int, let m = s["marker"] as? String { slides[i] = m } }
        var marks = (d["marks"] as? [[String: Any]] ?? []).compactMap { m in (m["label"] as? String).map { (t: jsonSeconds(m["t"]) ?? 0, label: $0) } }
            .sorted { $0.t < $1.t }
        var lines: [String] = [], said = false
        func take(until t: Double) {
            while let m = marks.first, m.t < t { lines.append("**Mark** [\(clockStamp(m.t))]: \(m.label)"); marks.removeFirst() }
        }
        for (i, turn) in (d["turns"] as? [[String: Any]] ?? []).enumerated() {
            let text = (turn["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let start = jsonSeconds(turn["start"]) ?? 0
            if let heading = headings[i] { lines.append("## \(heading)") }
            take(until: start)
            if let slide = slides[i] { lines.append("*\(slide)*") }
            lines.append("**\(turn["speaker"] as? String ?? "Speaker")** [\(clockStamp(start))]: \(text)")
            said = true
        }
        take(until: .infinity)
        return said ? lines.joined(separator: "\n\n") : nil
    }

    /// Words as a tool may count them. Chinese and Japanese have no spaces, so there each character counts.
    static func words(in text: String) -> Int {
        var count = 0, inside = false
        for c in text.unicodeScalars {
            if c.value <= 0x20 || (c.value > 0x7F && c.properties.isWhitespace) { inside = false; continue }
            if (0x3040...0x30FF).contains(c.value) || (0x3400...0x9FFF).contains(c.value) { count += 1; inside = false; continue }
            if !inside { count += 1; inside = true }
        }
        return count
    }

    // MARK: which recordings

    /// Everything Lectern knows of the class, oldest first: its lectures, and recordings without a transcript yet. One
    /// whose class is not known yet is listed in every class, because it may be of this one.
    static func rows(_ status: PipelineStatus, cls: String) -> [HandOverRow] {
        let lectures = status.lectures.filter { $0.cls == cls }.map { (lecture: $0, facts: lectureFields($0.json) ?? [:]) }
        let ids = Dictionary(lectures.compactMap { $0.facts["id"] as? String }.map { ($0, 1) }, uniquingKeysWith: +)
        var rows = lectures.map { x, facts in
            // A copy made in Finder has the id of the other one.
            let own = (facts["id"] as? String).flatMap { !$0.isEmpty && ids[$0] == 1 ? $0 : nil }
            return HandOverRow(id: own ?? x.json.path, file: x.json.path, title: x.topic, when: x.when, day: x.day, lecture: x,
                               imported: facts["engine"] as? String == "import", second: x.detail == "Second recording")
        }
        func add(_ name: String, _ file: URL, _ state: String) {
            let known = classOf(file, name)
            guard known == nil || known == cls else { return }
            let stem = file.deletingPathExtension().lastPathComponent, head = recordingHeading(stem, cls: known ?? "")
            let topic = head.title.hasPrefix("\(known ?? "") – ") ? String(head.title.dropFirst((known ?? "").count + 3)) : head.title
            rows.append(HandOverRow(id: file.path, file: file.path, title: topic, when: head.when, day: recordingStart(fromName: stem) ?? scheduleDay(String(stem.prefix(10))),
                                    problem: state + (known == nil && !cls.isEmpty ? " Its class is not known yet." : "")))
        }
        for w in status.inboxItems { add(w.name, inbox.appendingPathComponent(w.name), "Not transcribed yet.") }
        for name in waitingImports() { add(name, inbox.appendingPathComponent(name), "Not imported yet.") }
        for f in status.failed { add(f.name, f.isImport ? f.file.deletingLastPathComponent().appendingPathComponent(f.name) : f.file, "Transcribing failed.") }
        return rows.sorted { a, b in
            let (x, y) = (a.day ?? .distantFuture, b.day ?? .distantFuture)
            return x != y ? x < y : (a.file as NSString).lastPathComponent.localizedStandardCompare((b.file as NSString).lastPathComponent) == .orderedAscending
        }
    }

    /// Transcripts from another app that wait in the Inbox without a sound file, by the name Lectern noted for them.
    private static func waitingImports() -> [String] {
        let fm = FileManager.default, end = PipelineStatus.Failed.job
        let top = (try? fm.contentsOfDirectory(atPath: inbox.path)) ?? []
        let deeper = top.filter { !$0.hasPrefix(".") }.flatMap { folder in
            ((try? fm.contentsOfDirectory(atPath: inbox.appendingPathComponent(folder).path)) ?? []).map { "\(folder)/\($0)" }
        }
        return (top + deeper).filter { $0.hasSuffix(end) }.map { String($0.dropLast(end.count)) + ".txt" }.sorted()   // the ending is taken off again
    }

    /// The class a recording without a transcript will go to, where something says it: the recorder, its folder or its name.
    private static func classOf(_ file: URL, _ name: String) -> String? {
        if let said = loadSlotSidecar(file)["class"], !said.isEmpty { return said }
        let nicknames = vocabNicknames()
        let folder = name.contains("/") ? String(name.split(separator: "/")[0]) : ""
        for text in [folder, file.deletingPathExtension().lastPathComponent] where !text.isEmpty {
            let hits = Set(nicknames.filter { textNamesClass(text, words: [$0.className, $0.word]) }.map(\.className))
            if hits.count == 1 { return hits.first }
        }
        return nil
    }

    static func classes(_ status: PipelineStatus) -> [String] {
        Set(status.lectures.map(\.cls)).sorted { a, b in
            a.isEmpty != b.isEmpty ? b.isEmpty : a.localizedStandardCompare(b) == .orderedAscending
        }
    }

    // MARK: the files

    static func className(_ cls: String) -> String { cls.isEmpty ? "Unsorted" : cls }

    private static func when(_ row: HandOverRow) -> String {
        guard let day = row.day else { return "no date" }
        return stamp(day, "yyyy-MM-dd") + (row.lecture?.start.map { stamp($0, " HH:mm") } ?? "")
    }

    private static func note(_ row: HandOverRow) -> String {
        (row.isDraft ? ", draft" : "") + (row.imported ? ", imported" : "") + (row.second ? ", second recording" : "")
    }

    /// `picked` with their words, oldest first. `left` is what the person sees in the window and is not in the file, with the reason.
    static func files(_ cls: String, picked: [(row: HandOverRow, body: String, words: Int)], left: [(row: HandOverRow, why: String)], separate: Bool) -> [HandOverFile] {
        let rule = String(repeating: "=", count: 60)
        let blocks = picked.enumerated().map { n, x -> (text: String, words: Int) in
            var lines = [rule, "LECTURE \(n + 1) OF \(picked.count)", "Class: \(className(cls))",
                         "Date: " + (x.row.day.map { stamp($0, "EEEE") + " " } ?? "") + when(x.row), "Title: \(x.row.title)"]
            if x.row.isDraft { lines.append("Transcript: a draft, with more mistakes than a final one") }
            if x.row.imported { lines.append("Transcript: imported from another app") }
            if x.row.second { lines.append("Second recording of a lecture that was recorded twice") }
            lines += [rule, ""]
            return ((lines + [x.body, ""]).joined(separator: "\n"), words(in: lines.joined(separator: "\n")) + x.words)
        }
        let about = ["Speech recognition makes mistakes, so some words are wrong.",
                     "A time in brackets, such as [12:34], is the place in the recording of that lecture. Name the lecture's date and this time when you refer to something.",
                     "\"Mark\" is a moment the student marked in class. \"▸ Slides\" names the slide that was up."]
        if separate {
            var taken = Set<String>()
            return zip(picked, blocks).map { x, block in
                let stem = x.row.lecture?.json.deletingPathExtension().lastPathComponent ?? x.row.title
                let text = ([block.text] + about).joined(separator: "\n") + "\n"
                return HandOverFile(name: free(fileName(stem), "txt", taken: &taken), text: text, words: block.words + words(in: about.joined(separator: "\n")))
            }
        }
        var parts: [Range<Int>] = [], from = 0, sum = 0
        for (i, block) in blocks.enumerated() {
            if i > from, sum + block.words > mostWords { parts.append(from..<i); from = i; sum = 0 }
            sum += block.words
        }
        if from < blocks.count { parts.append(from..<blocks.count) }
        let days = picked.compactMap(\.row.day)
        let span = days.first.map { a in stamp(a, "yyyy-MM-dd") + (stamp(days.last!, "yyyy-MM-dd") == stamp(a, "yyyy-MM-dd") ? "" : " to " + stamp(days.last!, "yyyy-MM-dd")) }
        return parts.enumerated().map { p, range in
            var top = ["Lecture transcripts: \(className(cls))"] + about + [""]
            if parts.count > 1 { top.append("This is part \(p + 1) of \(parts.count). The other lectures are in the other parts.") }
            top.append("In this file:")
            top += range.map { "\($0 + 1). \(when(picked[$0].row)), \(picked[$0].row.title)\(note(picked[$0].row))" }
            if !left.isEmpty {
                top += ["", "Not in this file, so do not guess what was said there:"]
                top += left.map { "- \(when($0.row)), \($0.row.title): \($0.why)" }
            }
            let text = (top + [""] + range.map { blocks[$0].text }).joined(separator: "\n")
            let count = words(in: top.joined(separator: "\n")) + range.reduce(0) { $0 + blocks[$1].words }
            let name = "\(className(cls)) lectures" + (span.map { " \($0)" } ?? "") + (parts.count > 1 ? " (part \(p + 1) of \(parts.count))" : "")
            return HandOverFile(name: fileName(name) + ".txt", text: text, words: count)
        }
    }

    // MARK: on the disk

    /// A name every upload field and disk takes. Letters of other languages stay.
    static func fileName(_ raw: String) -> String {
        let odd = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines).union(.illegalCharacters)
        var name = raw.precomposedStringWithCanonicalMapping.components(separatedBy: odd).joined(separator: " ")
            .split(separator: " ").joined(separator: " ")
        name = String(name.drop { $0 == "." || $0 == " " })
        // The ending and a number still fit into the 255 bytes a name can have.
        while name.utf8.count > 200 { name.removeLast() }
        name = name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? "Lectures" : name
    }

    private static func free(_ stem: String, _ end: String, taken: inout Set<String>) -> String {
        var name = "\(stem).\(end)", n = 2
        while !taken.insert(name.lowercased()).inserted { name = "\(stem) (\(n)).\(end)"; n += 1 }
        return name
    }

    /// The folders Lectern works in. A text put there could be taken for the transcript of a recording.
    static func belongsToLectern(_ url: URL) -> Bool {
        func path(_ u: URL) -> String { u.standardizedFileURL.resolvingSymlinksInPath().path.lowercased() + "/" }
        let own = ["Inbox", "Transcripts", "Processed", "Failed", "Vocab"].map { meetingsDir.appendingPathComponent($0) }
            + [inbox, transcripts, URL(fileURLWithPath: lecternSupportDir.path)]
        let folder = path(url.deletingLastPathComponent()), whole = path(url)
        return own.map(path).contains { folder.hasPrefix($0) || whole.hasPrefix($0) }
    }

    private static func freeURL(_ url: URL) -> URL {
        let end = url.pathExtension, stem = url.deletingPathExtension().lastPathComponent
        var free = url, n = 2
        while FileManager.default.fileExists(atPath: free.path) {
            free = url.deletingLastPathComponent().appendingPathComponent("\(stem) (\(n))" + (end.isEmpty ? "" : ".\(end)"))
            n += 1
        }
        return free
    }

    /// One file goes where the person said, several into a new folder of that name. Only a file whose replacement was
    /// confirmed in the panel is replaced. Returns what was written.
    static func save(_ files: [HandOverFile], to picked: URL) throws -> URL {
        if files.count == 1 {
            let dest = picked.pathExtension.lowercased() == "txt" ? picked : freeURL(picked.appendingPathExtension("txt"))
            try Data(files[0].text.utf8).write(to: dest, options: .atomic)
            return dest
        }
        let folder = freeURL(picked)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do { for file in files { try Data(file.text.utf8).write(to: folder.appendingPathComponent(file.name)) } } catch {
            try? FileManager.default.removeItem(at: folder)   // it was made just now
            throw error
        }
        return folder
    }

    private static let shelf = FileManager.default.temporaryDirectory.appendingPathComponent("Lectern hand-over")

    /// Real files for a drag or the share menu: the upload field of a web page takes no promise of a file. Those of
    /// earlier hand-overs go after an hour, when nothing uploads them any more.
    static func temporary(_ files: [HandOverFile]) throws -> [URL] {
        tidy()
        let folder = shelf.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try files.map { file in
            let url = folder.appendingPathComponent(file.name)
            try Data(file.text.utf8).write(to: url)
            return url
        }
    }

    static func tidy() {
        let fm = FileManager.default
        for old in (try? fm.contentsOfDirectory(at: shelf, includingPropertiesForKeys: [.creationDateKey])) ?? []
        where ((try? old.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast) < Date().addingTimeInterval(-3600) {
            try? fm.removeItem(at: old)
        }
    }
}

// MARK: the window

/// The file as something to take hold of: drag it into a tool's page, or into Finder.
final class HandOverTile: NSView, NSDraggingSource {
    /// Makes the files. Empty when there is nothing to drag, or the note about the cloud came first.
    var files: () -> [URL] = { [] }
    var ready = false { didSet { alphaValue = ready ? 1 : 0.5; window?.invalidateCursorRects(for: self) } }
    let name = label("", weight: .medium), about = label("", size: 11, color: .secondaryLabelColor)
    private var tried = false

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        about.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let icon = NSImageView(image: NSWorkspace.shared.icon(for: .plainText))
        icon.widthAnchor.constraint(equalToConstant: 32).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 32).isActive = true
        icon.cell?.setAccessibilityElement(false)
        let row = hstack([icon, textColumn([name, about])], spacing: 10)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12), row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 10), row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func resetCursorRects() { if ready { addCursorRect(bounds, cursor: .openHand) } }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10)
        NSColor.controlAccentColor.withAlphaComponent(0.07).setFill()
        path.fill()
        NSColor.controlAccentColor.withAlphaComponent(0.5).setStroke()
        path.setLineDash([5, 4], count: 2, phase: 0)
        path.stroke()
    }

    override func mouseDown(with event: NSEvent) { tried = false }
    override func mouseDragged(with event: NSEvent) {
        guard ready, !tried else { return }
        tried = true
        let urls = files()
        guard !urls.isEmpty else { return }
        let at = convert(event.locationInWindow, from: nil)
        let items = urls.enumerated().map { i, url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let step = CGFloat(min(i, 4)) * 3
            item.setDraggingFrame(NSRect(x: at.x - 16 + step, y: at.y - 16 - step, width: 32, height: 32), contents: NSWorkspace.shared.icon(for: .plainText))
            return item
        }
        beginDraggingSession(with: items, event: event, source: self)
    }
    // Copy only: Finder would otherwise move the file away from under a page that still uploads it.
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}

final class HandOverWindow: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    let window: NSWindow
    private var status = PipelineStatus()
    private var cls = ""
    private var rows: [HandOverRow] = []          // of the class
    private var shown: [HandOverRow] = []         // those in the range of dates
    private var picked: Set<String> = []
    private var known: Set<String> = []
    private var rangeSet = false                  // the person chose dates; until then the range follows the lectures
    private var texts: [String: Said] = [:]
    private var reading = 0                       // the number of the last reading; an older one no longer counts
    private var drawn: [String] = []
    private var saved = ""

    /// What a lecture says, and which version of its files said it.
    private struct Said {
        let stamps: [FileStamp?]
        let body: String?
        let words: Int
        init(_ lecture: PipelineStatus.Lecture) {
            stamps = Self.stamps(lecture)
            body = autoreleasepool { HandOver.body(of: lecture) }
            words = body.map(HandOver.words) ?? 0
        }
        static func stamps(_ lecture: PipelineStatus.Lecture) -> [FileStamp?] { [FileStamp(lecture.transcript), FileStamp(lecture.json)] }
    }

    private let classPopup = NSPopUpButton(), formPopup = NSPopUpButton()
    private let from = NSDatePicker(), to = NSDatePicker()
    private let all = NSButton(checkboxWithTitle: "Select all", target: nil, action: nil)
    private let count = label("", size: 11, color: .secondaryLabelColor)
    private let table = NSTableView()
    private let notes = wrappingLabel("", size: 11, color: .secondaryLabelColor)
    private let tile = HandOverTile()
    private let share = glassButton("Share…", target: nil, action: nil)
    private let save = glassButton("Save…", role: .primary, target: nil, action: nil)

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 640),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Hand Over Lectures"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentMinSize = NSSize(width: 480, height: 460)
        build()
    }

    private func build() {
        for (control, name, action) in [(classPopup, "Class", #selector(pickClass)), (formPopup, "Make", #selector(pickForm))] {
            control.target = self
            control.action = action
            control.setAccessibilityLabel(name)
            control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        formPopup.addItems(withTitles: ["One file for all lectures", "One file per lecture"])
        for (picker, name) in [(from, "From"), (to, "To")] {
            picker.datePickerStyle = .textFieldAndStepper
            picker.datePickerElements = .yearMonthDay
            picker.calendar = localCalendar
            picker.target = self
            picker.action = #selector(pickDates(_:))
            picker.setAccessibilityLabel(name)
        }
        all.allowsMixedState = true
        for (button, action) in [(all, #selector(pickAll)), (share, #selector(shareClicked)), (save, #selector(saveClicked))] {
            button.target = self
            button.action = action
        }
        save.keyEquivalent = "\r"

        table.headerView = nil
        table.style = .inset
        table.selectionHighlightStyle = .none
        table.usesAlternatingRowBackgroundColors = false
        table.rowHeight = 42
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.addTableColumn(NSTableColumn(identifier: .init("lecture")))
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Lectures")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        table.backgroundColor = .clear
        let list = NSBox()
        list.boxType = .custom
        list.cornerRadius = 10
        list.borderColor = .separatorColor
        list.fillColor = .clear
        list.contentViewMargins = .zero
        list.contentView = scroll

        tile.files = { [weak self] in self?.dragged() ?? [] }
        let cloud = wrappingLabel("These tools run in the cloud, and some courses forbid uploading. Lectern itself sends nothing.", size: 11, color: .secondaryLabelColor)
        let help = linkButton("How to use the file in each tool", target: self, action: #selector(openGuide))
        let head = hstack([label("Class"), classPopup, spacer(), label("From"), from, label("to"), to])
        let picks = hstack([all, spacer(), count])
        let form = hstack([label("Make"), formPopup, spacer()])
        let foot = hstack([help, spacer(), share, save])
        let page = vstack([head, picks, list, notes, form, tile, cloud, foot], spacing: 10)
        page.setCustomSpacing(6, after: picks)
        page.detachesHiddenViews = true
        page.translatesAutoresizingMaskIntoConstraints = false
        glassify(page)
        let content = NSView()
        content.addSubview(page)
        for v in page.arrangedSubviews { v.widthAnchor.constraint(equalTo: page.widthAnchor).isActive = true }
        list.setContentHuggingPriority(.init(1), for: .vertical)
        list.heightAnchor.constraint(greaterThanOrEqualToConstant: 90).isActive = true
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: content.topAnchor, constant: 16), page.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            page.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20), page.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
        ])
        window.contentView = content
    }

    /// `only`: the lecture that is ticked. Without it the whole class is.
    func show(_ status: PipelineStatus, cls wanted: String?, only: PipelineStatus.Lecture? = nil) {
        HandOver.tidy()
        let classes = HandOver.classes(status)
        cls = only?.cls ?? wanted.flatMap { classes.contains($0) ? $0 : nil } ?? status.lectures.first?.cls ?? ""
        self.status = status
        startClass()
        if let only { picked = Set(rows.filter { $0.file == only.json.path }.map(\.id)) }
        fill()
        if let only, let i = shown.firstIndex(where: { $0.file == only.json.path }) { table.scrollRowToVisible(i) }
        if !window.isVisible { window.center() }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// The lectures were read again: a draft may be final now, and a recording transcribed.
    func reload(_ status: PipelineStatus) {
        guard window.isVisible else { return }
        self.status = status
        fill()
    }

    func windowWillClose(_: Notification) {
        reading += 1
        texts = [:]   // a semester is a few MB
    }

    private func startClass() {
        rangeSet = false
        saved = ""
        rows = HandOver.rows(status, cls: cls)
        known = Set(rows.map(\.id))
        picked = Set(rows.filter { !$0.second }.map(\.id))
    }

    // MARK: what it shows

    private func fill() {
        let classes = HandOver.classes(status), titles = classes.map(HandOver.className)
        if classPopup.itemTitles != titles {
            classPopup.removeAllItems()
            classPopup.menu?.items = titles.map { NSMenuItem(title: $0, action: nil, keyEquivalent: "") }   // two may have one name, and addItems drops one
        }
        if let i = classes.firstIndex(of: cls) { classPopup.selectItem(at: i) }

        // What is new is ticked only where everything was: somebody who picked a few wants those.
        let whole = rows.allSatisfy { $0.second || picked.contains($0.id) }
        rows = HandOver.rows(status, cls: cls)
        for row in rows where known.insert(row.id).inserted && whole && !row.second { picked.insert(row.id) }
        let days = rows.compactMap(\.day).map { localCalendar.startOfDay(for: $0) }
        if !rangeSet, let first = days.min(), let last = days.max() { from.dateValue = first; to.dateValue = last }
        from.isEnabled = !days.isEmpty
        to.isEnabled = !days.isEmpty
        let range = localCalendar.startOfDay(for: from.dateValue)...max(localCalendar.startOfDay(for: from.dateValue), localCalendar.startOfDay(for: to.dateValue))
        shown = rows.filter { row in row.day.map { range.contains(localCalendar.startOfDay(for: $0)) } ?? true }   // without a date it may belong here
        read()
        draw()
    }

    /// Reads what is new or changed off the main thread. Until then a lecture keeps the text it had.
    private func read() {
        let stale = rows.compactMap { row in row.lecture.map { (id: row.id, lecture: $0) } }.filter { texts[$0.id].map { $0.stamps } != Said.stamps($0.lecture) }
        reading += 1
        guard !stale.isEmpty else { return }
        let turn = reading
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let said = stale.map { ($0.id, Said($0.lecture)) }
            DispatchQueue.main.async {
                guard let self, self.reading == turn else { return }
                for (id, text) in said { self.texts[id] = text }
                self.draw()
            }
        }
    }

    private var unread: Bool { shown.contains { $0.lecture != nil && texts[$0.id] == nil } }
    private func canTick(_ row: HandOverRow) -> Bool { row.lecture != nil && texts[row.id].map { $0.body != nil } ?? true }
    private func isIn(_ row: HandOverRow) -> Bool { picked.contains(row.id) && row.lecture != nil && texts[row.id]?.body != nil }

    /// Why a recording has no words to hand over. Empty when it has.
    private func problem(_ row: HandOverRow) -> String {
        guard row.lecture != nil else { return row.problem }
        guard let said = texts[row.id], said.body == nil else { return "" }
        return said.stamps.allSatisfy { $0 == nil } ? "Its transcript is gone." : "Its transcript has no words, or can't be read."
    }

    private func about(_ row: HandOverRow) -> String {
        let problem = problem(row)
        if !problem.isEmpty { return [row.when, "No transcript. \(problem)"].filter { !$0.isEmpty }.joined(separator: " · ") }
        let words = texts[row.id].map { "\(Self.number($0.words)) words" } ?? "Reading…"
        return [row.when, row.lecture?.length ?? "", words, row.imported ? "Imported" : "", row.second ? "Second recording" : ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private static func number(_ n: Int) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US")
        f.numberStyle = .decimal
        return f.string(from: n as NSNumber) ?? "\(n)"
    }

    private func draw() {
        let now = shown.map { "\($0.id)\u{0}\($0.title)\u{0}\(about($0))\u{0}\($0.isDraft)\u{0}\(picked.contains($0.id))" }
        if now != drawn {
            drawn = now
            let place = table.enclosingScrollView?.contentView.bounds.origin
            table.reloadData()
            if let place { table.scroll(place) }
        }
        summarise()
    }

    /// Everything under the list, and the line over it.
    private func summarise() {
        let can = shown.filter(canTick), inside = shown.filter(isIn), without = shown.filter { !problem($0).isEmpty }
        all.isEnabled = !can.isEmpty
        all.state = can.isEmpty || inside.isEmpty ? .off : inside.count == can.count ? .on : .mixed
        count.stringValue = "\(inside.count) of \(shown.count) picked"
        var lines: [String] = []
        if !without.isEmpty { lines.append(without.count == 1 ? "1 recording has no transcript and is left out." : "\(without.count) recordings have no transcript and are left out.") }
        let drafts = inside.filter(\.isDraft).count
        if drafts > 0 { lines.append(drafts == 1 ? "1 picked lecture is a draft, which has more mistakes than a final transcript." : "\(drafts) picked lectures are drafts, which have more mistakes than final transcripts.") }
        let ready = !inside.isEmpty && !unread
        tile.ready = ready
        share.isEnabled = ready
        save.isEnabled = ready
        if ready {
            let files = make(), words = files.map(\.words).reduce(0, +)
            let size = "about \(Self.number(words < 1000 ? words : (words + 500) / 1000 * 1000)) words"
            tile.name.stringValue = files.count == 1 ? files[0].name : "\(files.count) text files"
            tile.about.stringValue = "Drag \(files.count == 1 ? "it" : "them") into Gemini Notebook, ChatGPT or Claude · \(size)"
            if separate == false, files.count > 1 { lines.append("They make \(files.count) files, because Gemini Notebook takes at most 500,000 words in one.") }
        } else {
            tile.name.stringValue = unread ? "Reading the transcripts…" : "Nothing to hand over"
            tile.about.stringValue = unread ? "" : "Pick at least one lecture that has a transcript."
        }
        tile.name.toolTip = tile.name.stringValue
        if !saved.isEmpty { lines.append(saved) }
        notes.stringValue = lines.joined(separator: "\n")
        notes.isHidden = lines.isEmpty
    }

    private var separate: Bool { formPopup.indexOfSelectedItem == 1 }

    private func make() -> [HandOverFile] {
        let inside = shown.filter(isIn)
        let left = shown.filter { !isIn($0) }.map { row -> (row: HandOverRow, why: String) in
            let why = problem(row)
            return (row, why.isEmpty ? "not picked" : "no transcript. \(why)")
        }
        return HandOver.files(cls, picked: inside.map { ($0, texts[$0.id]?.body ?? "", texts[$0.id]?.words ?? 0) }, left: left, separate: separate)
    }

    // MARK: choices

    private func changed() { saved = ""; fill() }

    @objc private func pickClass() {
        let classes = HandOver.classes(status)
        guard classes.indices.contains(classPopup.indexOfSelectedItem) else { return }
        cls = classes[classPopup.indexOfSelectedItem]
        startClass()
        fill()
    }
    @objc private func pickForm() { saved = ""; summarise() }
    @objc private func pickDates(_ sender: NSDatePicker) {
        rangeSet = true
        if from.dateValue > to.dateValue { if sender === from { to.dateValue = from.dateValue } else { from.dateValue = to.dateValue } }
        changed()
    }
    @objc private func pickAll() {
        let can = shown.filter(canTick), on = !can.allSatisfy { picked.contains($0.id) }
        for row in can { if on { picked.insert(row.id) } else { picked.remove(row.id) } }
        changed()
    }
    @objc private func tick(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        if sender.state == .on { picked.insert(id) } else { picked.remove(id) }
        changed()
    }

    @objc private func openGuide() { if !stayingOutOfTheWay { NSWorkspace.shared.open(HandOver.guide) } }

    // MARK: handing over

    /// The files as the transcripts are at this moment. Nil when a lecture that is ticked can no longer be read: the
    /// person hears about it first, so that nobody studies from a file with a hole in it.
    private func ready() -> [HandOverFile]? {
        let before = shown.filter(isIn)
        guard !before.isEmpty else { return nil }
        for row in before { if let x = row.lecture, texts[row.id]?.stamps != Said.stamps(x) { texts[row.id] = Said(x) } }
        let lost = before.filter { !isIn($0) }
        draw()
        guard lost.isEmpty else {
            tell(lost.count == 1 ? "“\(lost[0].title)” has no transcript any more" : "\(lost.count) lectures have no transcript any more",
                 "Lectern may be writing it again right now. Nothing was made. Try again in a moment, or go on without it.")
            return nil
        }
        return make()
    }

    private func tell(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    private static let notedKey = "handOverNoted"
    /// Shown once, before the first file leaves this window.
    private func noted() -> Bool {
        if UserDefaults.standard.bool(forKey: Self.notedKey) { return true }
        let alert = NSAlert()
        alert.messageText = "These tools run in the cloud"
        alert.informativeText = "What you upload to Gemini Notebook, ChatGPT or Claude leaves this Mac. The file holds the words of your lecturer and of students who spoke, with any names you gave them. Some courses forbid uploading, so check the rules of yours first.\n\nLectern itself sends nothing. It only makes the file."
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        UserDefaults.standard.set(true, forKey: Self.notedKey)
        return true
    }

    private func temporary() -> [URL] {
        guard let files = ready() else { return [] }
        do { return try HandOver.temporary(files) } catch {
            tell("The file could not be made", error.localizedDescription)
            return []
        }
    }

    private func dragged() -> [URL] {
        guard UserDefaults.standard.bool(forKey: Self.notedKey) else {
            // The mouse button is still down. After the note the file is dragged again.
            DispatchQueue.main.async { _ = self.noted() }
            return []
        }
        return temporary()
    }

    @objc private func shareClicked() {
        guard noted() else { return }
        let urls = temporary()
        if !urls.isEmpty { NSSharingServicePicker(items: urls).show(relativeTo: share.bounds, of: share, preferredEdge: .minY) }
    }

    @objc private func saveClicked() {
        guard noted(), let files = ready(), let url = place(for: files) else { return }
        guard !HandOver.belongsToLectern(url) else {
            return tell("Pick another folder", "Lectern works in this one, and could take the file for a transcript. Downloads or the desktop is a good place.")
        }
        do {
            let made = try HandOver.save(files, to: url)
            saved = "Saved: \(displayPath(made))"
            summarise()
        } catch { tell("The file could not be saved", error.localizedDescription) }
    }

    /// Asks where to. For several files, the name is that of a new folder.
    private func place(for files: [HandOverFile]) -> URL? {
        if stayingOutOfTheWay { return env["LECTERN_TEST_SAVE_TO"].map { URL(fileURLWithPath: $0) } }
        let panel = NSSavePanel()
        if files.count == 1 {
            panel.nameFieldStringValue = files[0].name
            panel.allowedContentTypes = [.plainText]
        } else {
            panel.nameFieldStringValue = HandOver.fileName("\(HandOver.className(cls)) lectures")
            panel.message = "\(files.count) files go into a new folder with this name."
        }
        return panel.runModal() == .OK ? panel.url : nil
    }

    // MARK: list

    func numberOfRows(in _: NSTableView) -> Int { shown.count }
    func tableView(_: NSTableView, shouldSelectRow _: Int) -> Bool { false }
    func tableView(_: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        let x = shown[row], can = canTick(x)
        let box = NSButton(checkboxWithTitle: x.title, target: self, action: #selector(tick(_:)))
        box.identifier = .init(x.id)
        box.state = can && picked.contains(x.id) ? .on : .off
        box.isEnabled = can
        box.lineBreakMode = .byTruncatingTail
        box.toolTip = x.title
        box.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let line = label(about(x), size: 11, color: .secondaryLabelColor)
        line.toolTip = line.stringValue
        line.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let cell = NSTableCellView()
        for v in [box, line] { v.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(v) }
        var end = cell.trailingAnchor
        if x.isDraft {
            let badge = TranscriptBadge(final: false)
            cell.addSubview(badge)
            badge.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4).isActive = true
            badge.centerYAnchor.constraint(equalTo: cell.centerYAnchor).isActive = true
            end = badge.leadingAnchor
        }
        NSLayoutConstraint.activate([
            box.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4), box.topAnchor.constraint(equalTo: cell.topAnchor, constant: 4),
            box.trailingAnchor.constraint(lessThanOrEqualTo: end, constant: -8),
            line.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 24), line.topAnchor.constraint(equalTo: box.bottomAnchor, constant: 1),
            line.trailingAnchor.constraint(lessThanOrEqualTo: end, constant: -8),
        ])
        return cell
    }
}

// The Lectures page: every recording on the left, the transcript on the right, so a lecture
// can be read in the window. Times in the transcript jump the player when the audio file is still there.
import Cocoa
import AVFoundation

struct TranscriptTurn {
    let speaker: String
    let start: Double
    let text: String
}

struct TranscriptMark {
    let t: Double
    let label: String
}

struct TranscriptSlide {
    let turn: Int
    let marker: String
}

struct TranscriptChapter {
    let turn: Int
    let heading: String
}

struct TranscriptDoc {
    var title: String
    var when: String
    var detail: String
    var duration: Double?
    var audio: URL?
    var notes: URL?
    var markdown: URL
    var turns: [TranscriptTurn]
    var marks: [TranscriptMark]
    var slides: [TranscriptSlide]
    var chapters: [TranscriptChapter]
    var body: String          // markdown fallback when the JSON has no turns
}

func clockStamp(_ seconds: Double) -> String {
    let s = max(0, Int(seconds.rounded(.down)))
    if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) }
    return String(format: "%02d:%02d", s / 60, s % 60)
}

/// A recording's heading: dated names use the class and topic; anything else is the file name.
func recordingHeading(_ stem: String, cls: String) -> (when: String, title: String) {
    if !cls.isEmpty, let head = lectureHeading(stem, cls: cls) { return head }
    guard let m = stem.range(of: #"^\d{4}-\d{2}-\d{2}( \d{2}\.\d{2})?"#, options: .regularExpression) else {
        return ("", stem)
    }
    let parts = stem[m].split(separator: " ").map(String.init)
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
    guard let day = f.date(from: parts[0]) else { return ("", stem) }
    let when = stamp(day, "EEE MMM d") + (parts.count > 1 ? ", " + parts[1].replacingOccurrences(of: ".", with: ":") : "")
    let rest = stem[m.upperBound...].trimmingCharacters(in: .whitespaces)
    return (when, rest.isEmpty ? stem : rest)
}

func lectureDetail(_ d: [String: Any]) -> (detail: String, rating: String?) {
    let rating = (d["quality"] as? [String: Any])?["rating"] as? String
    if d["alternate_of"] != nil { return ("Second recording", rating) }
    if let rating { return ("Audio \(rating)", rating) }
    let engine = d["engine"] as? String
    return ((engine == "qwen3-asr" || engine == "cohere-asr") ? "Accurate" : "Fast draft", nil)
}

func audioURL(from d: [String: Any]) -> URL? {
    guard let path = d["audio"] as? String, !path.isEmpty else { return nil }
    let url = URL(fileURLWithPath: path)
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
}

/// Every finished transcript: class folders, then unsorted files in Transcripts/. Newest first.
func allRecordings() -> [PipelineStatus.Lecture] {
    let fm = FileManager.default
    var found: [(stem: String, file: URL, cls: String)] = []
    func take(_ folder: URL, cls: String) {
        for f in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where f.hasSuffix(".json") && !f.hasSuffix(".fast.json") {
            found.append((String(f.dropLast(5)), folder.appendingPathComponent(f), cls))
        }
    }
    take(transcripts, cls: "")
    for name in (try? fm.contentsOfDirectory(atPath: transcripts.path)) ?? [] where !name.hasPrefix(".") {
        let folder = transcripts.appendingPathComponent(name)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else { continue }
        take(folder, cls: name)
    }
    let dated = found.filter { $0.stem.range(of: #"^\d{4}-\d{2}-\d{2}"#, options: .regularExpression) != nil }
        .sorted { $0.stem > $1.stem }
    let rest = found.filter { $0.stem.range(of: #"^\d{4}-\d{2}-\d{2}"#, options: .regularExpression) == nil }
        .sorted { $0.stem.localizedStandardCompare($1.stem) == .orderedAscending }
    return (dated + rest).map { item in
        let head = recordingHeading(item.stem, cls: item.cls)
        let folder = item.file.deletingLastPathComponent()
        let d = (try? JSONSerialization.jsonObject(with: Data(contentsOf: item.file))) as? [String: Any] ?? [:]
        let info = lectureDetail(d)
        let notes = folder.appendingPathComponent("\(item.stem).notes.md")
        return .init(when: head.when, title: head.title, detail: info.detail, rating: info.rating,
                     transcript: folder.appendingPathComponent("\(item.stem).md"),
                     notes: fm.fileExists(atPath: notes.path) ? notes : nil,
                     json: item.file, cls: item.cls, audio: audioURL(from: d))
    }
}

func loadTranscript(_ lecture: PipelineStatus.Lecture) -> TranscriptDoc {
    let d = (try? JSONSerialization.jsonObject(with: Data(contentsOf: lecture.json))) as? [String: Any] ?? [:]
    var turns: [TranscriptTurn] = []
    for raw in d["turns"] as? [[String: Any]] ?? [] {
        let text = (raw["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { continue }
        turns.append(.init(speaker: raw["speaker"] as? String ?? "Speaker",
                           start: raw["start"] as? Double ?? 0, text: text))
    }
    var marks: [TranscriptMark] = []
    for raw in d["marks"] as? [[String: Any]] ?? [] {
        guard let label = raw["label"] as? String, !label.isEmpty else { continue }
        marks.append(.init(t: raw["t"] as? Double ?? 0, label: label))
    }
    var slides: [TranscriptSlide] = []
    for raw in d["slides"] as? [[String: Any]] ?? [] {
        guard let marker = raw["marker"] as? String, !marker.isEmpty else { continue }
        slides.append(.init(turn: raw["turn"] as? Int ?? 0, marker: marker))
    }
    var chapters: [TranscriptChapter] = []
    for raw in d["chapters"] as? [[String: Any]] ?? [] {
        let heading = raw["heading"] as? String ?? ""
        guard !heading.isEmpty else { continue }
        chapters.append(.init(turn: raw["turn"] as? Int ?? 0, heading: heading))
    }
    var body = ""
    if turns.isEmpty, let md = try? String(contentsOf: lecture.transcript, encoding: .utf8) {
        if let cut = md.range(of: "\n---\n") { body = String(md[cut.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines) }
        else { body = md.trimmingCharacters(in: .whitespacesAndNewlines) }
    }
    return TranscriptDoc(title: lecture.title, when: lecture.when, detail: lecture.detail,
                         duration: d["duration"] as? Double, audio: lecture.audio ?? audioURL(from: d),
                         notes: lecture.notes, markdown: lecture.transcript, turns: turns, marks: marks,
                         slides: slides, chapters: chapters, body: body)
}

func speakerColor(_ name: String) -> NSColor {
    if name == "Instructor" { return .systemBlue }
    if name.hasPrefix("Student") { return .systemOrange }
    if name == "Mark" { return .systemPurple }
    return .labelColor
}

/// The transcript as selectable text: speakers, times, slide lines, marks and chapters.
func transcriptAttributed(_ doc: TranscriptDoc, showingNotes: Bool) -> NSAttributedString {
    let out = NSMutableAttributedString()
    let para = NSMutableParagraphStyle()
    para.lineSpacing = 3
    para.paragraphSpacing = 12
    let bodyFont = NSFont.systemFont(ofSize: 14)
    let body: [NSAttributedString.Key: Any] = [.font: bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: para]
    func add(_ text: String, _ attrs: [NSAttributedString.Key: Any]) {
        out.append(NSAttributedString(string: text, attributes: attrs))
    }
    if showingNotes, let notes = doc.notes, let text = try? String(contentsOf: notes, encoding: .utf8) {
        add(text.trimmingCharacters(in: .whitespacesAndNewlines) + "\n", body)
        return out
    }
    if doc.turns.isEmpty {
        if doc.body.isEmpty {
            add("This recording has no transcript text yet.\n",
                [.font: bodyFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para])
        } else {
            add(doc.body + "\n", body)
        }
        return out
    }
    var markIndex = 0
    let marks = doc.marks.sorted { $0.t < $1.t }
    func flushMarks(before t: Double) {
        while markIndex < marks.count && marks[markIndex].t < t {
            let m = marks[markIndex]
            add("Mark  ", [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.systemPurple, .paragraphStyle: para])
            add(clockStamp(m.t) + "  ", [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular),
                                         .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para,
                                         .link: URL(string: "lectern://t/\(m.t)")!])
            add(m.label + "\n", [.font: bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: para])
            markIndex += 1
        }
    }
    for (i, turn) in doc.turns.enumerated() {
        if let chapter = doc.chapters.first(where: { $0.turn == i }) {
            add(chapter.heading + "\n", [.font: NSFont.systemFont(ofSize: 16, weight: .semibold),
                                         .foregroundColor: NSColor.labelColor, .paragraphStyle: para])
        }
        for slide in doc.slides where slide.turn == i {
            add(slide.marker + "\n", [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para])
        }
        flushMarks(before: turn.start)
        add(turn.speaker + "  ", [.font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                                  .foregroundColor: speakerColor(turn.speaker), .paragraphStyle: para])
        add(clockStamp(turn.start) + "\n", [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular),
                                            .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para,
                                            .link: URL(string: "lectern://t/\(turn.start)")!])
        add(turn.text + "\n", body)
    }
    flushMarks(before: .greatestFiniteMagnitude)
    return out
}

/// The selected recording, with a rounded highlight that still draws off screen.
final class RecordingRow: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        NSColor.controlAccentColor.withAlphaComponent(isEmphasized ? 0.18 : 0.10).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 3), xRadius: 8, yRadius: 8).fill()
    }
}

/// Lectures: a list of recordings and the transcript of the one that is selected.
final class RecordingBrowser: NSView, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate,
                              NSTextViewDelegate, AVAudioPlayerDelegate {
    private var lectures: [PipelineStatus.Lecture] = []
    private var shown: [PipelineStatus.Lecture] = []
    private var selectedJSON: URL?
    private var showingNotes = false
    private var player: AVAudioPlayer?
    private var playerURL: URL?
    private var tick: Timer?
    private let search = NSSearchField()
    private let classPopup = NSPopUpButton()
    private let table = NSTableView()
    private let titleLabel = label("", size: 20, weight: .semibold)
    private let metaLabel = wrappingLabel("", size: 12, color: .secondaryLabelColor)
    private let playButton = glassButton("Play", symbol: "play.fill", target: nil, action: nil)
    private let timeLabel = label("", size: 12, color: .secondaryLabelColor)
    private let notesButton = glassButton("Notes", target: nil, action: nil)
    private let fileButton = glassButton("Show file", symbol: "folder", target: nil, action: nil)
    private let emptyLabel = wrappingLabel("Pick a recording to read its transcript.", size: 13, color: .secondaryLabelColor)
    private let textView = NSTextView()
    private let textScroll = NSScrollView()
    private let playRow = NSStackView()
    var onOpenTranscripts: () -> Void = {}

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        search.placeholderString = "Search recordings"
        search.delegate = self
        search.sendsSearchStringImmediately = true
        classPopup.target = self
        classPopup.action = #selector(filterChanged)
        if #available(macOS 26, *) {
            search.controlSize = .regular
            classPopup.bezelStyle = .glass
            classPopup.borderShape = .capsule
        }
        let col = NSTableColumn(identifier: .init("recording"))
        table.addTableColumn(col)
        table.headerView = nil
        table.rowHeight = 52
        table.style = .plain
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.allowsEmptySelection = false
        table.focusRingType = .none
        table.selectionHighlightStyle = .regular
        table.usesAlternatingRowBackgroundColors = false
        let listScroll = NSScrollView()
        listScroll.documentView = table
        listScroll.hasVerticalScroller = true
        listScroll.autohidesScrollers = true
        listScroll.drawsBackground = false
        listScroll.borderType = .noBorder

        playButton.target = self
        playButton.action = #selector(togglePlay)
        notesButton.target = self
        notesButton.action = #selector(toggleNotes)
        fileButton.target = self
        fileButton.action = #selector(showFile)
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        playRow.orientation = .horizontal
        playRow.alignment = .centerY
        playRow.spacing = 8
        playRow.addArrangedSubview(playButton)
        playRow.addArrangedSubview(timeLabel)
        playRow.addArrangedSubview(spacer())
        playRow.addArrangedSubview(notesButton)
        playRow.addArrangedSubview(fileButton)

        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.isRichText = true
        textView.delegate = self
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.isAutomaticLinkDetectionEnabled = false
        textView.linkTextAttributes = [
            .foregroundColor: NSColor.secondaryLabelColor,
            .underlineStyle: 0,
            .cursor: NSCursor.pointingHand,
        ]
        textScroll.documentView = textView
        textScroll.hasVerticalScroller = true
        textScroll.autohidesScrollers = true
        textScroll.drawsBackground = false
        textScroll.borderType = .noBorder
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true

        let left = NSView()
        let right = NSView()
        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.translatesAutoresizingMaskIntoConstraints = false
        for v in [search, classPopup, listScroll, left, right, titleLabel, metaLabel, playRow, emptyLabel, textScroll] {
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        left.addSubview(search)
        left.addSubview(classPopup)
        left.addSubview(listScroll)
        right.addSubview(titleLabel)
        right.addSubview(metaLabel)
        right.addSubview(playRow)
        right.addSubview(emptyLabel)
        right.addSubview(textScroll)
        split.addArrangedSubview(left)
        split.addArrangedSubview(right)
        addSubview(split)
        NSLayoutConstraint.activate([
            split.topAnchor.constraint(equalTo: topAnchor),
            split.leadingAnchor.constraint(equalTo: leadingAnchor),
            split.trailingAnchor.constraint(equalTo: trailingAnchor),
            split.bottomAnchor.constraint(equalTo: bottomAnchor),
            left.widthAnchor.constraint(greaterThanOrEqualToConstant: 250),
            left.widthAnchor.constraint(lessThanOrEqualToConstant: 340),
            // Lectures fills the window under the title bar. Keep the search field and the
            // transcript heading below the title and toolbar.
            search.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 14),
            search.leadingAnchor.constraint(equalTo: left.leadingAnchor, constant: 12),
            search.trailingAnchor.constraint(equalTo: left.trailingAnchor, constant: -12),
            classPopup.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8),
            classPopup.leadingAnchor.constraint(equalTo: search.leadingAnchor),
            classPopup.trailingAnchor.constraint(equalTo: search.trailingAnchor),
            listScroll.topAnchor.constraint(equalTo: classPopup.bottomAnchor, constant: 8),
            listScroll.leadingAnchor.constraint(equalTo: left.leadingAnchor),
            listScroll.trailingAnchor.constraint(equalTo: left.trailingAnchor),
            listScroll.bottomAnchor.constraint(equalTo: left.bottomAnchor),
            titleLabel.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 18),
            titleLabel.leadingAnchor.constraint(equalTo: right.leadingAnchor, constant: 22),
            titleLabel.trailingAnchor.constraint(equalTo: right.trailingAnchor, constant: -22),
            metaLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            metaLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            metaLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            playRow.topAnchor.constraint(equalTo: metaLabel.bottomAnchor, constant: 10),
            playRow.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            playRow.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            textScroll.topAnchor.constraint(equalTo: playRow.bottomAnchor, constant: 8),
            textScroll.leadingAnchor.constraint(equalTo: right.leadingAnchor, constant: 14),
            textScroll.trailingAnchor.constraint(equalTo: right.trailingAnchor, constant: -10),
            textScroll.bottomAnchor.constraint(equalTo: right.bottomAnchor, constant: -10),
            emptyLabel.centerXAnchor.constraint(equalTo: right.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: right.centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualTo: right.widthAnchor, constant: -48),
        ])
        split.setHoldingPriority(.defaultLow + 1, forSubviewAt: 0)
        left.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        showEmpty("Transcripts show up here once a recording has been through the fast pass.")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        noteLayout("move")
    }

    override func layout() {
        super.layout()
        noteLayout("layout")
    }

    private func noteLayout(_ why: String) {
        let line = "\(why) safeTop=\(safeAreaInsets.top) superTop=\(superview?.safeAreaInsets.top ?? -1) search=\(search.frame) bounds=\(bounds) layout=\(window?.contentLayoutRect ?? .zero)\n"
        if let h = FileHandle(forWritingAtPath: "/tmp/lectern-ui/layout.txt") {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else {
            try? line.write(toFile: "/tmp/lectern-ui/layout.txt", atomically: true, encoding: .utf8)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func reload(_ next: [PipelineStatus.Lecture]) {
        lectures = next
        refillClasses()
        applyFilter(keepSelection: true)
    }

    /// The strings the self-test reads: the list, then the open transcript.
    func dumpLines() -> [String] {
        var lines = ["Lectures", "Search recordings"]
        if let cls = classPopup.titleOfSelectedItem { lines.append(cls) }
        if shown.isEmpty { lines.append("None yet") }
        for x in shown {
            if !x.when.isEmpty { lines.append(x.when) }
            lines.append(x.title)
            lines.append(x.detail)
            if x.notes != nil { lines.append("Notes") }
        }
        lines.append(titleLabel.stringValue)
        lines.append(metaLabel.stringValue)
        if !playButton.isHidden { lines.append(playButton.title) }
        if !notesButton.isHidden { lines.append(notesButton.title) }
        if !fileButton.isHidden { lines.append(fileButton.title) }
        if !emptyLabel.isHidden { lines.append(emptyLabel.stringValue) }
        if !textView.string.isEmpty { lines.append(textView.string) }
        return lines.filter { !$0.isEmpty }
    }

    // MARK: list

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        RecordingRow()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let x = shown[row]
        let cell = NSTableCellView()
        let title = label(x.title, weight: .medium)
        title.lineBreakMode = .byTruncatingTail
        let named = !x.cls.isEmpty && (x.title == x.cls || x.title.hasPrefix(x.cls + " –"))
        let bits = [x.when, x.cls.isEmpty ? "Unsorted" : (named ? "" : x.cls), x.detail].filter { !$0.isEmpty }
        let sub = label(bits.joined(separator: " · "), size: 11, color: .secondaryLabelColor)
        sub.lineBreakMode = .byTruncatingTail
        let text = vstack([title, sub], spacing: 2)
        text.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(text)
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 10),
            text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        guard row >= 0, row < shown.count else { return }
        open(shown[row], resetNotes: shown[row].json != selectedJSON)
    }

    func controlTextDidChange(_ obj: Notification) { applyFilter(keepSelection: true) }

    @objc private func filterChanged() { applyFilter(keepSelection: true) }

    private func refillClasses() {
        let picked = classPopup.titleOfSelectedItem
        classPopup.removeAllItems()
        classPopup.addItem(withTitle: "All classes")
        let names = Array(Set(lectures.map { $0.cls.isEmpty ? "Unsorted" : $0.cls })).sorted()
        for n in names { classPopup.addItem(withTitle: n) }
        if let picked, classPopup.indexOfItem(withTitle: picked) >= 0 { classPopup.selectItem(withTitle: picked) }
    }

    private func applyFilter(keepSelection: Bool) {
        let q = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cls = classPopup.titleOfSelectedItem ?? "All classes"
        shown = lectures.filter { x in
            if cls != "All classes" {
                let name = x.cls.isEmpty ? "Unsorted" : x.cls
                if name != cls { return false }
            }
            if q.isEmpty { return true }
            return [x.title, x.when, x.cls, x.detail].joined(separator: " ").lowercased().contains(q)
        }
        table.reloadData()
        if shown.isEmpty {
            selectedJSON = nil
            stopPlayback()
            showEmpty(lectures.isEmpty
                      ? "Transcripts show up here once a recording has been through the fast pass."
                      : "No recordings match that search.")
            return
        }
        let keep = keepSelection ? shown.firstIndex(where: { $0.json == selectedJSON }) : nil
        let row = keep ?? 0
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
        open(shown[row], resetNotes: shown[row].json != selectedJSON)
    }

    // MARK: reader

    private func open(_ lecture: PipelineStatus.Lecture, resetNotes: Bool) {
        if resetNotes { showingNotes = false }
        let switching = lecture.json != selectedJSON
        selectedJSON = lecture.json
        let doc = loadTranscript(lecture)
        titleLabel.stringValue = doc.title
        var meta = [doc.when, lecture.cls.isEmpty ? "Unsorted" : lecture.cls, doc.detail]
        if let d = doc.duration { meta.append(clockStamp(d)) }
        metaLabel.stringValue = meta.filter { !$0.isEmpty }.joined(separator: " · ")
        notesButton.isHidden = doc.notes == nil
        notesButton.title = showingNotes ? "Transcript" : "Notes"
        fileButton.isHidden = false
        emptyLabel.isHidden = true
        textScroll.isHidden = false
        titleLabel.isHidden = false
        metaLabel.isHidden = false
        playRow.isHidden = false
        let kept = textScroll.contentView.bounds.origin
        textView.textStorage?.setAttributedString(transcriptAttributed(doc, showingNotes: showingNotes))
        if switching { textView.scrollToBeginningOfDocument(nil) }
        else { textScroll.contentView.scroll(to: kept); textScroll.reflectScrolledClipView(textScroll.contentView) }
        preparePlayer(doc.audio, duration: doc.duration, keep: !switching)
    }

    private func showEmpty(_ message: String) {
        titleLabel.isHidden = true
        metaLabel.isHidden = true
        playRow.isHidden = true
        textScroll.isHidden = true
        emptyLabel.isHidden = false
        emptyLabel.stringValue = message
        textView.string = ""
        notesButton.isHidden = true
        fileButton.isHidden = true
        playButton.isHidden = true
        playerURL = nil
    }

    private func preparePlayer(_ url: URL?, duration: Double?, keep: Bool) {
        if keep, url == playerURL, player != nil { return }
        stopPlayback()
        playerURL = url
        guard let url, let p = try? AVAudioPlayer(contentsOf: url) else {
            playButton.isHidden = true
            timeLabel.stringValue = ""
            player = nil
            return
        }
        p.delegate = self
        p.prepareToPlay()
        player = p
        playButton.isHidden = false
        playButton.title = "Play"
        playButton.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: "Play")
        let total = duration ?? p.duration
        timeLabel.stringValue = "\(clockStamp(0)) / \(clockStamp(total))"
    }

    private func stopPlayback() {
        tick?.invalidate(); tick = nil
        player?.stop()
        player = nil
    }

    @objc private func togglePlay() {
        guard let player else { return }
        if player.isPlaying {
            player.pause()
            tick?.invalidate(); tick = nil
            playButton.title = "Play"
            playButton.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: "Play")
        } else {
            player.play()
            playButton.title = "Pause"
            playButton.image = NSImage(systemSymbolName: "pause.fill", accessibilityDescription: "Pause")
            tick?.invalidate()
            tick = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.updateTime() }
        }
    }

    private func updateTime() {
        guard let player else { return }
        timeLabel.stringValue = "\(clockStamp(player.currentTime)) / \(clockStamp(player.duration))"
        if !player.isPlaying && player.currentTime >= player.duration - 0.05 {
            playButton.title = "Play"
            playButton.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: "Play")
            tick?.invalidate(); tick = nil
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        playButton.title = "Play"
        playButton.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: "Play")
        tick?.invalidate(); tick = nil
        updateTime()
    }

    private func seek(_ t: Double) {
        guard let player else { return }
        player.currentTime = min(max(0, t), player.duration)
        if !player.isPlaying { togglePlay() }
        updateTime()
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        let raw = (link as? URL)?.absoluteString ?? (link as? String) ?? ""
        guard raw.hasPrefix("lectern://t/"), let t = Double(raw.dropFirst("lectern://t/".count)) else { return false }
        seek(t)
        return true
    }

    @objc private func toggleNotes() {
        showingNotes.toggle()
        if let json = selectedJSON, let lecture = lectures.first(where: { $0.json == json }) {
            open(lecture, resetNotes: false)
        }
    }

    @objc private func showFile() {
        guard let json = selectedJSON, let lecture = lectures.first(where: { $0.json == json }) else { return }
        let url = showingNotes ? (lecture.notes ?? lecture.transcript) : lecture.transcript
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

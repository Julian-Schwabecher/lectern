// The Lectern window: a sidebar of pages (Overview, Lectures, Schedule, Models, Settings) beside scrolling
// grouped cards, with Record in the toolbar. Lectures is a recording view: the list, and the transcript to read.
// On macOS 26 and later the sidebar and toolbar are Liquid Glass.
// What it shows comes from the pipeline's own files (readPipelineStatus) and from the app (live, the hooks below);
// it writes only the settings it shows (reminder, audio, menu bar, model choice).
import Cocoa

final class LinkButton: NSButton { var url: URL? }

/// The window accepts a schedule dropped on it.
class DropView: NSView {
    var onDrop: (URL) -> Void = { _ in }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ? .copy : []
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let url = (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first else { return false }
        onDrop(url)
        return true
    }
}

enum Page: Int, CaseIterable {
    case overview, lectures, schedule, models, settings
    var title: String { ["Overview", "Lectures", "Schedule", "Models", "Settings"][rawValue] }
    var symbol: String { ["waveform", "doc.text", "calendar", "cpu", "gearshape"][rawValue] }
}

/// One page: a scroll view whose document is a centred column of cards.
final class PageView {
    let scroll = NSScrollView()
    let column = NSStackView()

    init(_ page: Page) {
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 10
        column.translatesAutoresizingMaskIntoConstraints = false
        let doc = TopDownView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(column)
        scroll.documentView = doc
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = true
        let width = column.widthAnchor.constraint(equalTo: doc.widthAnchor, constant: -64)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            column.topAnchor.constraint(equalTo: doc.topAnchor, constant: 18),
            column.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -28),
            column.centerXAnchor.constraint(equalTo: doc.centerXAnchor),
            column.widthAnchor.constraint(lessThanOrEqualToConstant: 640),
            width,
        ])
        add(pageTitle(page.title), after: 14)
    }

    /// Adds a view across the column. after: the room below it.
    func add(_ v: NSView, after: CGFloat = 10) {
        column.addArrangedSubview(v)
        v.translatesAutoresizingMaskIntoConstraints = false
        if v is CardView || v is NSStackView { v.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
        column.setCustomSpacing(after, after: v)
    }

    /// A card with its title above it.
    func section(_ title: String?, _ card: NSView, footnote: NSView? = nil) {
        if let title {
            let t = sectionTitle(title)
            let pad = hstack([t], spacing: 0)
            pad.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 0)
            add(pad, after: 6)
        }
        add(card, after: footnote == nil ? 22 : 6)
        if let footnote {
            let pad = hstack([footnote], spacing: 0)
            pad.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
            footnote.translatesAutoresizingMaskIntoConstraints = false
            footnote.widthAnchor.constraint(equalTo: pad.widthAnchor, constant: -8).isActive = true
            add(pad, after: 22)
        }
    }

    func clear(keepingTitle: Bool = true) {
        for (i, v) in column.arrangedSubviews.enumerated() where !(keepingTitle && i == 0) { v.removeFromSuperview() }
    }
}

final class StatusWindow: NSObject, NSWindowDelegate, NSToolbarDelegate, NSTableViewDataSource, NSTableViewDelegate,
                          @unchecked Sendable {
    let window: NSWindow
    private let split = NSSplitViewController()
    private let sidebar = NSTableView()
    private let detail = NSViewController()
    private var pages: [Page: PageView] = [:]
    private let recordings = RecordingBrowser()
    private(set) var current: Page = .overview
    private var timer: Timer?
    private var liveTimer: Timer?
    private var lastStatus = PipelineStatus(health: ["Checking…"])
    // Overview, kept so the live parts update every second without a rebuild
    private let heroIcon = NSImageView()
    private let heroTitle = label("", size: 17, weight: .semibold)
    private let heroDetail = wrappingLabel("", color: .secondaryLabelColor)
    private let recordCard = CardView()
    private let classPopup = NSPopUpButton()
    private var recordItem: NSToolbarItem?
    private var recordingShown: Bool?
    /// Overview's accurate-pass row and hero follow a running job without waiting for the 15 s refresh.
    private var accurateShown: Bool?
    private var messageShown: String?
    /// The Schedule page's class list. Open until the header is clicked; a refresh keeps that choice.
    private var classListOpen = true
    // Settings and Models, built once and kept in step by syncSettings()
    private let reminderSwitch = NSSwitch()
    private let reminderDelay = NSPopUpButton()
    private let menuBarShowSwitch = NSSwitch()
    private let menuBarIconPopup = NSPopUpButton()
    private let menuBarDotSwitch = NSSwitch()
    private let menuBarTimeSwitch = NSSwitch()
    private var menuBarItemSwitches: [String: NSSwitch] = [:]
    private let micInputPopup = NSPopUpButton()
    private var micInputUIDs: [String] = []
    private let micVolumeSlider = NSSlider(value: 0.5, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let micVolumeLabel = valueLabel("—")
    private let audioQualityPopup = NSPopUpButton()
    private let silenceWarnSwitch = NSSwitch()
    private let lidCloseSwitch = NSSwitch()
    private let catalog: ModelCatalog?
    private let specNote = wrappingLabel(" ", size: 12, color: .secondaryLabelColor)
    private let recommendCard = CardView()
    private let draftMarket = CardView()
    private let accurateMarket = CardView()
    private let modelNote = wrappingLabel(" ", size: 11, color: .secondaryLabelColor)
    private let downloadsCard = CardView()
    private let downloadsNote = wrappingLabel(" ", size: 11, color: .secondaryLabelColor)
    private let iconPicker = AppIconPicker()
    private static let delays = [0, 2, 5, 10, 15]
    private static let recordID = NSToolbarItem.Identifier("record")
    private static let refreshID = NSToolbarItem.Identifier("refresh")

    /// What only the app knows: the recording in progress, its last message, the next class.
    var live: () -> (recording: String, message: String, next: String) = { ("", "", "") }
    var onDelayChange: () -> Void = {}
    var onMenuBarChange: () -> Void = {}
    var scheduleSummary: () -> String = { "Calendar" }
    var hasUpload: () -> Bool = { false }
    var onUpload: () -> Void = {}
    var onPaste: () -> Void = {}
    var onUseCalendar: () -> Void = {}
    var scheduleCleared: () -> Bool = { false }
    var onClear: () -> Void = {}
    var onFile: (URL) -> Void = { _ in }
    // What the window's buttons do: the app's own menu actions.
    var classNames: () -> [String] = { [] }
    var onRecord: (String?) -> Void = { _ in }   // a class name, or nil to ask for a name
    var onRecordSystem: (String?) -> Void = { _ in }   // this Mac's audio, not the microphone
    var onRecordEvent: () -> Void = {}
    var onStop: () -> Void = {}
    var onMark: (String) -> Void = { _ in }
    var onSetup: () -> Void = {}
    var onMore: () -> Void = {}
    var onAdvanced: () -> Void = {}
    var onCheckForUpdates: () -> Void = {}
    var onRunAccurate: () -> Void = {}
    var accurateRunning: () -> Bool = { false }
    var onOpenTranscripts: () -> Void = {}
    var onOpenInbox: () -> Void = {}
    var onOpenLog: () -> Void = {}

    override init() {
        catalog = loadModelCatalog()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "Lectern"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.minSize = NSSize(width: 720, height: 480)
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.setFrameAutosaveName("LecternMain")
        for p in Page.allCases { pages[p] = PageView(p) }
        heroIcon.widthAnchor.constraint(equalToConstant: 36).isActive = true
        buildModels()
        buildSettings()
        let toolbar = NSToolbar(identifier: "LecternToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar

        let holder = DropView()
        holder.onDrop = { [weak self] url in self?.onFile(url) }
        detail.view = holder
        let side = NSViewController()
        side.view = sidebarScroll()
        let sideItem = NSSplitViewItem(sidebarWithViewController: side)
        sideItem.minimumThickness = 190
        sideItem.maximumThickness = 260
        sideItem.canCollapse = true
        let mainItem = NSSplitViewItem(viewController: detail)
        mainItem.minimumThickness = 460
        split.addSplitViewItem(sideItem)
        split.addSplitViewItem(mainItem)
        split.splitView.autosaveName = "LecternSplit"
        window.contentViewController = split
        window.setContentSize(NSSize(width: 900, height: 640))
        select(.overview)
    }

    // MARK: sidebar

    private func sidebarScroll() -> NSView {
        let col = NSTableColumn(identifier: .init("page"))
        sidebar.addTableColumn(col)
        sidebar.headerView = nil
        sidebar.style = .sourceList
        sidebar.rowSizeStyle = .default
        sidebar.dataSource = self
        sidebar.delegate = self
        sidebar.backgroundColor = .clear
        sidebar.focusRingType = .none
        let scroll = NSScrollView()
        scroll.documentView = sidebar
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        return scroll
    }

    func numberOfRows(in tableView: NSTableView) -> Int { Page.allCases.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let page = Page(rawValue: row)!
        let cell = NSTableCellView()
        let image = NSImageView(image: NSImage(systemSymbolName: page.symbol, accessibilityDescription: nil)!)
        image.symbolConfiguration = .init(pointSize: 14, weight: .regular)
        let text = NSTextField(labelWithString: page.title)
        text.font = .systemFont(ofSize: 13)
        cell.imageView = image
        cell.textField = text
        let row = hstack([image, text], spacing: 8)
        row.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(row)
        NSLayoutConstraint.activate([
            image.widthAnchor.constraint(equalToConstant: 20),
            row.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            row.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
            row.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if let p = Page(rawValue: sidebar.selectedRow), p != current { select(p) }
    }

    /// Shows a page (the sidebar, ⌘1…⌘5, Settings… in the app menu).
    func select(_ page: Page) {
        current = page
        if sidebar.selectedRow != page.rawValue {
            sidebar.selectRowIndexes(IndexSet(integer: page.rawValue), byExtendingSelection: false)
        }
        let pane: NSView = page == .lectures ? recordings : pages[page]!.scroll
        detail.view.subviews.forEach { $0.removeFromSuperview() }
        pane.translatesAutoresizingMaskIntoConstraints = false
        detail.view.addSubview(pane)
        // Lectures is a plain view under the title bar. Keep the page below the title and toolbar
        // so the window title and the search field each have their own row.
        let top = page == .lectures ? detail.view.safeAreaLayoutGuide.topAnchor : detail.view.topAnchor
        NSLayoutConstraint.activate([
            pane.topAnchor.constraint(equalTo: top),
            pane.leadingAnchor.constraint(equalTo: detail.view.leadingAnchor),
            pane.trailingAnchor.constraint(equalTo: detail.view.trailingAnchor),
            pane.bottomAnchor.constraint(equalTo: detail.view.bottomAnchor),
        ])
    }

    // MARK: toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, Self.refreshID, Self.recordID]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        item.target = self
        item.isBordered = true
        switch id {
        case Self.refreshID:
            item.label = "Refresh"
            item.toolTip = "Check the pipeline again"
            item.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Refresh")
            item.action = #selector(refreshClicked)
        case Self.recordID:
            item.action = #selector(recordClicked)
            if #available(macOS 26, *) { item.style = .prominent; item.backgroundTintColor = .systemRed }
            recordItem = item
            updateRecordItem(recording: !live().recording.isEmpty)
        default: return nil
        }
        return item
    }

    private func updateRecordItem(recording: Bool) {
        guard let item = recordItem else { return }
        item.label = recording ? "Stop" : "Record"
        item.toolTip = recording ? "Stop and save the recording" : "Record a lecture or meeting"
        item.image = NSImage(systemSymbolName: recording ? "stop.fill" : "record.circle", accessibilityDescription: item.label)
    }

    @objc private func refreshClicked() { refresh() }

    @objc private func recordClicked() {
        if live().recording.isEmpty { onRecord(nil) } else { onStop() }
        DispatchQueue.main.async { self.updateLive() }
    }

    // MARK: overview

    private func fillOverview(_ s: PipelineStatus) {
        let page = pages[.overview]!
        page.clear()
        let l = live()

        // The state of things, in one line, with the problems under it.
        let checking = s.health == ["Checking…"]
        let symbol = checking ? "hourglass" : s.allGood ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
        heroIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 30, weight: .regular))
        heroIcon.contentTintColor = checking ? .secondaryLabelColor : s.allGood ? .systemGreen : .systemOrange
        heroTitle.stringValue = checking ? "Checking…" : s.allGood ? "All good" : "Needs attention"
        var lines = s.allGood || checking ? [] : s.health
        if !l.message.isEmpty { lines.append(l.message) }
        if lines.isEmpty { lines = [s.allGood ? "Recordings are transcribed as they come in." : ""] }
        heroDetail.stringValue = lines.joined(separator: "\n")
        heroDetail.textColor = s.allGood || checking ? .secondaryLabelColor : .labelColor
        let heroText = vstack([heroTitle, heroDetail], spacing: 3)
        let hero = hstack([heroIcon, heroText], spacing: 14, align: .top)
        heroText.widthAnchor.constraint(equalTo: hero.widthAnchor, constant: -50).isActive = true
        heroDetail.widthAnchor.constraint(equalTo: heroText.widthAnchor).isActive = true
        let heroCard = CardView()
        heroCard.add(hero, vertical: 16, horizontal: 16)
        page.add(heroCard, after: 22)

        page.section("Record", recordCard)
        recordingShown = nil
        accurateShown = accurateRunning()
        messageShown = l.message
        updateLive()

        var accurate = s.host.isEmpty ? "On this Mac, overnight on power" : "On the GPU host (\(s.host))"
        if !s.host.isEmpty && s.hostDown { accurate = "GPU host unreachable, drafts wait (\(s.host))" }
        if s.jobs > 0 { accurate += ", \(s.jobs) out" }
        if accurateRunning() { accurate = "Active job" }
        let rows: [(String, String, NSColor, String)] = [
            ("Saved in", "folder.fill", .systemBlue, shortHomePath(meetingsDir)),
            ("Inbox", "tray.fill", .systemIndigo, s.inbox == 0 ? "Empty" : "\(s.inbox) waiting"),
            ("Drafts", "doc.badge.clock.fill", .systemOrange, s.drafts == 0 ? "None waiting" : "\(s.drafts) waiting for the accurate pass"),
            ("Accurate pass", "sparkles", s.hostDown ? .systemRed : .systemPurple, accurate),
            ("Last run", "clock.fill", .systemGray, s.lastRun.map { ago($0) } ?? "Never"),
            ("Next up", "calendar", .systemRed, l.next.isEmpty ? "None in the next 14 days" : l.next),
        ]
        let pipeline = CardView()
        for r in rows {
            pipeline.add(formRow(r.0, icon: IconTile(r.1, color: r.2), accessory: valueLabel(r.3)), separatorInset: 48)
        }
        page.section("Pipeline", pipeline)

        let run = glassButton(accurateRunning() ? "Accurate pass running…" : "Run accurate pass now", symbol: "bolt.fill",
                              target: self, action: #selector(runAccurateClicked))
        run.isEnabled = !accurateRunning()
        let actions = hstack([glassButton("Transcripts", symbol: "folder", target: self, action: #selector(transcriptsClicked)),
                              glassButton("Inbox", symbol: "tray", target: self, action: #selector(inboxClicked)),
                              glassButton("Log", symbol: "list.bullet.rectangle", target: self, action: #selector(logClicked)),
                              spacer(), run], spacing: 8)
        page.add(actions)
    }

    /// The parts that change every second while recording: the Record card, the toolbar button, the window's subtitle.
    private func updateLive() {
        let l = live()
        let recording = !l.recording.isEmpty
        window.subtitle = recording ? "Recording \(l.recording)" : ""
        updateRecordItem(recording: recording)
        if current == .overview, let shown = accurateShown, shown != accurateRunning() || messageShown != l.message {
            fillOverview(lastStatus)
            return
        }
        if recordingShown == recording {
            // Only the elapsed time moves: change the text in place.
            func find(_ v: NSView) -> NSTextField? {
                if let t = v as? NSTextField, t.identifier?.rawValue == "elapsed" { return t }
                return v.subviews.lazy.compactMap(find).first
            }
            if recording { find(recordCard)?.stringValue = l.recording }
            return
        }
        recordingShown = recording
        recordCard.removeAllRows()
        if recording {
            let now = label(l.recording, weight: .medium)
            now.identifier = .init("elapsed")
            now.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            let stop = glassButton("Stop & save", symbol: "stop.fill", role: .destructive, target: self, action: #selector(stopClicked))
            recordCard.add(formRow("Recording", icon: IconTile("record.circle.fill", color: .systemRed),
                                   accessory: hstack([now, stop], spacing: 12)), minHeight: 56)
            let marks = [
                ("Didn't follow", "didn't follow"),
                ("This matters", "this matters"),
                ("Deadline", "deadline"),
            ].map { title, label -> NSButton in
                let b = glassButton(title, target: self, action: #selector(markClicked(_:)))
                b.identifier = .init(label)
                return b
            }
            recordCard.add(formRow("Mark", subtitle: "A timestamp in the transcript.",
                                   accessory: hstack(marks, spacing: 8)), minHeight: 44)
        } else {
            let picked = classPopup.titleOfSelectedItem
            classPopup.removeAllItems()
            classPopup.addItem(withTitle: "Name it…")
            for c in classNames() { classPopup.addItem(withTitle: c) }
            if let picked, classPopup.indexOfItem(withTitle: picked) >= 0 { classPopup.selectItem(withTitle: picked) }
            classPopup.target = nil
            if #available(macOS 26, *) { classPopup.bezelStyle = .glass; classPopup.borderShape = .capsule }
            let rec = glassButton("Record", symbol: "record.circle", role: .destructive, target: self, action: #selector(recordFromCard))
            let more = glassButton("⋯", target: self, action: #selector(recordEventFromCard))
            more.toolTip = "One-off recording"
            more.setAccessibilityLabel("One-off recording")
            more.setContentCompressionResistancePriority(.required, for: .horizontal)
            more.setContentHuggingPriority(.required, for: .horizontal)
            let micLine: String
            if let mic = MicInput.selected()?.name {
                micLine = "Saved into the inbox and transcribed on this Mac. Records from \(mic)."
            } else {
                micLine = "Saved into the inbox and transcribed on this Mac."
            }
            let controls = hstack([classPopup, rec, more], spacing: 8)
            recordCard.add(formRow("Record now", subtitle: micLine,
                                   icon: IconTile("mic.fill", color: .systemRed),
                                   accessory: controls), vertical: 10, minHeight: 56)
            controls.setContentCompressionResistancePriority(.required, for: .horizontal)
            let recMac = glassButton("Record system audio", symbol: "speaker.wave.2.fill", role: .destructive,
                                     target: self, action: #selector(recordSystemFromCard))
            recordCard.add(formRow("System audio", subtitle: "A class playing here, or a call on headphones. Not the microphone.",
                                   icon: IconTile("speaker.wave.2.fill", color: .systemOrange),
                                   accessory: recMac), vertical: 10, minHeight: 56)
        }
    }

    @objc private func recordFromCard() {
        let i = classPopup.indexOfSelectedItem
        onRecord(i <= 0 ? nil : classPopup.titleOfSelectedItem)
        DispatchQueue.main.async { self.updateLive() }
    }

    @objc private func recordSystemFromCard() {
        let i = classPopup.indexOfSelectedItem
        onRecordSystem(i <= 0 ? nil : classPopup.titleOfSelectedItem)
        DispatchQueue.main.async { self.updateLive() }
    }

    @objc private func recordEventFromCard() {
        onRecordEvent()
        DispatchQueue.main.async { self.updateLive() }
    }

    @objc private func stopClicked() {
        onStop()
        DispatchQueue.main.async { self.updateLive() }
    }

    @objc private func markClicked(_ sender: NSButton) {
        if let label = sender.identifier?.rawValue { onMark(label) }
    }

    @objc private func runAccurateClicked() { onRunAccurate(); DispatchQueue.main.async { self.fillOverview(self.lastStatus) } }
    @objc private func transcriptsClicked() { onOpenTranscripts() }
    @objc private func inboxClicked() { onOpenInbox() }
    @objc private func logClicked() { onOpenLog() }

    // MARK: lectures

    private func fillLectures(_ s: PipelineStatus) {
        recordings.onOpenTranscripts = { [weak self] in self?.onOpenTranscripts() }
        recordings.reload(s.lectures)
    }

    // MARK: schedule

    private func fillSchedule() {
        let page = pages[.schedule]!
        page.clear()
        let l = live()
        let card = CardView()
        card.add(formRow("Class times from", icon: IconTile("calendar", color: .systemRed), accessory: valueLabel(scheduleSummary())),
                 separatorInset: 48)
        card.add(formRow("Next up", icon: IconTile("clock.fill", color: .systemOrange),
                         accessory: valueLabel(l.next.isEmpty ? "None in the next 14 days" : l.next)), separatorInset: 48)
        page.section("Schedule", card)

        let classes = CardView()
        let names = classNames()
        if names.isEmpty {
            classes.add(formRow("No classes on the calendar yet",
                                subtitle: "Classes appear here when the calendar, or an uploaded schedule, has them.",
                                icon: IconTile("list.bullet", color: .systemBlue)), separatorInset: 48)
        } else {
            for name in names {
                classes.add(formRow(name, icon: IconTile("book.closed.fill", color: .systemBlue)),
                            separatorInset: 48)
            }
        }
        page.add(classListHeader(), after: classListOpen ? 6 : 22)
        if classListOpen { page.add(classes, after: 22) }

        let drop = DropZone()
        drop.onDrop = { [weak self] url in self?.onFile(url) }
        let hint = wrappingLabel("A photo, PDF, or calendar file. Labs and practicals are left out. You can set the start and end of classes when you import.", size: 12, color: .secondaryLabelColor)
        hint.alignment = .center
        let dropText = vstack([NSImageView(image: NSImage(systemSymbolName: "square.and.arrow.down",
                                                          accessibilityDescription: nil)!.withSymbolConfiguration(.init(pointSize: 22, weight: .light))!),
                               label("Drop a timetable here", weight: .medium), hint], spacing: 6, align: .centerX)
        dropText.translatesAutoresizingMaskIntoConstraints = false
        drop.addSubview(dropText)
        NSLayoutConstraint.activate([
            dropText.centerXAnchor.constraint(equalTo: drop.centerXAnchor),
            dropText.centerYAnchor.constraint(equalTo: drop.centerYAnchor),
            dropText.widthAnchor.constraint(lessThanOrEqualTo: drop.widthAnchor, constant: -40),
            drop.heightAnchor.constraint(equalToConstant: 150),
        ])
        page.add(drop, after: 12)
        drop.widthAnchor.constraint(equalTo: page.column.widthAnchor).isActive = true

        var buttons: [NSView] = [glassButton("Upload schedule…", symbol: "arrow.up.doc", target: self, action: #selector(uploadClicked)),
                                 glassButton("Paste schedule", symbol: "doc.on.clipboard", target: self, action: #selector(pasteClicked))]
        if hasUpload() || scheduleCleared() {
            buttons.append(glassButton("Use calendar", symbol: "calendar", target: self, action: #selector(calendarClicked)))
        }
        buttons.append(spacer())
        if !scheduleCleared() {
            let clear = glassButton("Clear schedule", symbol: "trash", target: self, action: #selector(clearClicked))
            clear.contentTintColor = .systemRed
            buttons.append(clear)
        }
        page.add(hstack(buttons))
    }

    /// Disclosure header for the class list. The chevron shows whether the names are open.
    private func classListHeader() -> NSView {
        let b = NSButton(title: "Class list", target: self, action: #selector(toggleClassList))
        b.isBordered = false
        b.bezelStyle = .inline
        b.image = NSImage(systemSymbolName: classListOpen ? "chevron.down" : "chevron.right",
                          accessibilityDescription: classListOpen ? "Collapse class list" : "Expand class list")
        b.imagePosition = .imageLeading
        b.font = .systemFont(ofSize: 13, weight: .semibold)
        b.alignment = .left
        let pad = hstack([b], spacing: 0)
        pad.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 0)
        return pad
    }

    @objc private func toggleClassList() {
        classListOpen.toggle()
        fillSchedule()
    }

    /// Self-test: open or close the class list without a click.
    func setClassListOpen(_ open: Bool) {
        classListOpen = open
        fillSchedule()
    }

    @objc private func uploadClicked() { onUpload() }
    @objc private func pasteClicked() { onPaste() }
    @objc private func calendarClicked() { onUseCalendar() }
    @objc private func clearClicked() { onClear() }

    // MARK: models

    private func buildModels() {
        let page = pages[.models]!
        guard catalog != nil else {
            modelNote.stringValue = "Model list missing (\(modelCatalogURL().path))."
            page.add(modelNote)
            page.section("On this Mac", downloadsCard, footnote: downloadsNote)
            return
        }
        let specPad = hstack([specNote], spacing: 0)
        specPad.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        specNote.translatesAutoresizingMaskIntoConstraints = false
        specNote.widthAnchor.constraint(equalTo: specPad.widthAnchor, constant: -8).isActive = true
        page.add(specPad, after: 14)
        page.section("Recommended for this Mac", recommendCard, footnote: modelNote)
        page.section("Draft marketplace", draftMarket)
        page.section("Accurate pass marketplace", accurateMarket)
        page.section("On this Mac", downloadsCard, footnote: downloadsNote)
    }

    private func marketButton(title: String, id: String, action: Selector, primary: Bool) -> NSButton {
        let b = glassButton(title, role: primary ? .primary : .normal, size: .small, target: self, action: action)
        b.identifier = NSUserInterfaceItemIdentifier(id)
        return b
    }

    private func refreshMarket() {
        guard let catalog else { return }
        let ids = currentModelIds()
        let rec = recommendedPair(catalog)
        let host = accurateHost()
        var spec = "\(machineChip()), \(machineMemoryGB()) GB, macOS \(machineMacOSMajor())."
        if !host.isEmpty { spec += " Accurate pass on \(host)." }
        specNote.stringValue = spec

        recommendCard.removeAllRows()
        let fastName = catalog.fast.first { $0.id == rec.fast }?.name ?? rec.fast
        let accName = catalog.accurate.first { $0.id == rec.accurate }?.name ?? rec.accurate
        let usingRec = ids.fast == rec.fast && ids.accurate == rec.accurate
        recommendCard.add(formRow("Draft", subtitle: "Minutes after a recording lands.",
                                  icon: IconTile("hare.fill", color: .systemTeal),
                                  accessory: valueLabel(fastName)), separatorInset: 48)
        recommendCard.add(formRow("Accurate pass", subtitle: host.isEmpty ? "Overnight on this Mac." : "On the GPU host.",
                                  icon: IconTile("sparkles", color: .systemPurple),
                                  accessory: valueLabel(accName)), separatorInset: 48)
        recommendCard.add(formRow(usingRec ? "Using the recommended pair" : "Recommended pair",
                                  subtitle: rec.reason,
                                  icon: IconTile("checkmark.seal.fill", color: .systemBlue),
                                  accessory: usingRec ? valueLabel("In use") : marketButton(title: "Use recommended", id: rec.level, action: #selector(useRecommended), primary: true)),
                          separatorInset: 48)

        draftMarket.removeAllRows()
        for option in catalog.fast {
            let inUse = option.id == ids.fast
            let recommended = option.id == rec.fast
            let accessory: NSView = inUse ? valueLabel("In use") : marketButton(title: "Use", id: "fast:\(option.id)", action: #selector(useMarketModel(_:)), primary: recommended)
            draftMarket.add(formRow(option.name, subtitle: modelMarketSubtitle(option, accurate: false, recommended: recommended),
                                    icon: IconTile(recommended ? "star.fill" : "hare.fill", color: recommended ? .systemBlue : .systemTeal),
                                    accessory: accessory), separatorInset: 48)
        }

        accurateMarket.removeAllRows()
        for option in catalog.accurate {
            let inUse = option.id == ids.accurate
            let recommended = option.id == rec.accurate
            let accessory: NSView = inUse ? valueLabel("In use") : marketButton(title: "Use", id: "accurate:\(option.id)", action: #selector(useMarketModel(_:)), primary: recommended)
            accurateMarket.add(formRow(option.id == "off" ? "Off, keep the draft" : option.name,
                                       subtitle: modelMarketSubtitle(option, accurate: true, recommended: recommended),
                                       icon: IconTile(option.id == "off" ? "pause.circle.fill" : (recommended ? "star.fill" : "sparkles"),
                                                      color: option.id == "off" ? .systemGray : (recommended ? .systemBlue : .systemPurple)),
                                       accessory: accessory), separatorInset: 48)
        }
        modelNote.stringValue = "Pick a draft for the fast pass and a model for the accurate pass. The first use of a model downloads it. Next run picks this up. Transcripts already finished are left alone."
    }

    /// What the menus show before a choice file exists: the saved pair, else the installed draft, else the defaults.
    private func currentModelIds() -> (fast: String, accurate: String) {
        guard let catalog else { return ("", "") }
        let saved = savedModelChoice()
        let plistFast = launchAgentEnv("meeting-transcriber", "ASR_MODEL")
        let fastId: String = {
            if let s = saved?.fast, catalog.fast.contains(where: { $0.id == s }) { return s }
            if catalog.fast.contains(where: { $0.id == plistFast }) { return plistFast }
            return catalog.defaultFast
        }()
        let accurateId = (saved?.accurate).flatMap { id in catalog.accurate.contains(where: { $0.id == id }) ? id : nil }
            ?? catalog.defaultAccurate
        return (fastId, accurateId)
    }

    @objc private func useRecommended() {
        guard let catalog else { return }
        let rec = recommendedPair(catalog)
        writeModelChoice(fast: rec.fast, accurate: rec.accurate, level: rec.level)
        syncSettings()
    }

    @objc private func useMarketModel(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue else { return }
        let ids = currentModelIds()
        var fast = ids.fast, accurate = ids.accurate
        if raw.hasPrefix("fast:") { fast = String(raw.dropFirst(5)) }
        if raw.hasPrefix("accurate:") { accurate = String(raw.dropFirst(9)) }
        let keep = catalog?.levels.first { $0.fast == fast && $0.accurate == accurate }?.id
        writeModelChoice(fast: fast, accurate: accurate, level: keep)
        syncSettings()
    }

    // MARK: settings

    private func buildSettings() {
        let page = pages[.settings]!
        reminderSwitch.target = self
        reminderSwitch.action = #selector(toggleReminder)
        reminderDelay.target = self
        reminderDelay.action = #selector(pickDelay)
        reminderDelay.addItems(withTitles: Self.delays.map { $0 == 0 ? "at the start" : "\($0) min after it starts" })
        if #available(macOS 26, *) { reminderDelay.bezelStyle = .glass; reminderDelay.borderShape = .capsule }
        micInputPopup.target = self
        micInputPopup.action = #selector(pickMicInput)
        if #available(macOS 26, *) { micInputPopup.bezelStyle = .glass; micInputPopup.borderShape = .capsule }
        micVolumeSlider.target = self
        micVolumeSlider.action = #selector(changeMicVolume)
        micVolumeSlider.isContinuous = true
        micVolumeSlider.widthAnchor.constraint(equalToConstant: 140).isActive = true
        audioQualityPopup.target = self
        audioQualityPopup.action = #selector(pickAudioQuality)
        for q in AudioPref.qualities {
            audioQualityPopup.addItem(withTitle: q.title)
            audioQualityPopup.lastItem?.representedObject = q.id
        }
        if #available(macOS 26, *) { audioQualityPopup.bezelStyle = .glass; audioQualityPopup.borderShape = .capsule }
        silenceWarnSwitch.target = self
        silenceWarnSwitch.action = #selector(toggleSilenceWarn)
        lidCloseSwitch.target = self
        lidCloseSwitch.action = #selector(toggleLidClose)
        menuBarShowSwitch.target = self
        menuBarShowSwitch.action = #selector(toggleMenuBarShow)
        menuBarIconPopup.target = self
        menuBarIconPopup.action = #selector(pickMenuBarIcon)
        for icon in MenuBarPref.icons {
            menuBarIconPopup.addItem(withTitle: icon.title)
            menuBarIconPopup.lastItem?.representedObject = icon.id
        }
        if #available(macOS 26, *) { menuBarIconPopup.bezelStyle = .glass; menuBarIconPopup.borderShape = .capsule }
        menuBarDotSwitch.target = self
        menuBarDotSwitch.action = #selector(toggleMenuBarDot)
        menuBarTimeSwitch.target = self
        menuBarTimeSwitch.action = #selector(toggleMenuBarTime)
        let audio = CardView()
        audio.add(formRow("Input", subtitle: "Automatic uses this Mac's microphone, or a desk mic, while AirPods are connected.",
                          icon: IconTile("mic.fill", color: .systemRed), accessory: micInputPopup), separatorInset: 48)
        audio.add(formRow("Input volume", subtitle: "The level of the microphone a recording will use.",
                          icon: IconTile("speaker.wave.2.fill", color: .systemBlue),
                          accessory: hstack([micVolumeSlider, micVolumeLabel], spacing: 8)), separatorInset: 48)
        audio.add(formRow("Quality", subtitle: "The Inbox recording. Standard is 96 kbps, enough for a lecture.",
                          icon: IconTile("waveform", color: .systemPurple), accessory: audioQualityPopup), separatorInset: 48)
        audio.add(formRow("Warn when silent", subtitle: "After 10 s of dead-silent input, play an alert.",
                          icon: IconTile("speaker.slash.fill", color: .systemOrange), accessory: silenceWarnSwitch), separatorInset: 48)
        audio.add(formRow("Stop when the lid closes", subtitle: "A MacBook cuts the built-in microphone when the lid shuts.",
                          icon: IconTile("laptopcomputer", color: .systemGray), accessory: lidCloseSwitch), separatorInset: 48)
        page.section("Audio", audio)
        let menuBar = CardView()
        menuBar.add(formRow("Show Lectern in the menu bar",
                            subtitle: "The Dock app and this window stay. Turn this back on here.",
                            icon: IconTile("menubar.rectangle", color: .systemBlue), accessory: menuBarShowSwitch),
                    separatorInset: 48)
        menuBar.add(formRow("Icon", subtitle: "The idle icon. Recording can still replace it with the red dot.",
                            icon: IconTile("mic", color: .systemRed), accessory: menuBarIconPopup),
                    separatorInset: 48)
        menuBar.add(formRow("Show the red dot while recording",
                            subtitle: "The menu bar icon turns into a red recording dot.",
                            icon: IconTile("record.circle.fill", color: .systemRed), accessory: menuBarDotSwitch),
                    separatorInset: 48)
        menuBar.add(formRow("Show the elapsed time while recording",
                            subtitle: "The time in red beside the icon. System audio also shows Mac.",
                            icon: IconTile("timer", color: .systemOrange), accessory: menuBarTimeSwitch),
                    separatorInset: 48)
        page.section("Menu bar", menuBar)
        let menuItems = CardView()
        for item in MenuBarPref.items {
            let sw = NSSwitch()
            sw.target = self
            sw.action = #selector(toggleMenuBarItem(_:))
            sw.identifier = NSUserInterfaceItemIdentifier(item.key)
            menuBarItemSwitches[item.key] = sw
            menuItems.add(formRow(item.title, subtitle: item.subtitle,
                                  icon: IconTile("filemenu.and.selection", color: .systemIndigo), accessory: sw),
                          separatorInset: 48)
        }
        page.section("Menu bar items", menuItems)
        let reminder = CardView()
        reminder.add(formRow("Ask to record on this Mac when a class starts", subtitle: "A banner at the top right, with no sound.",
                             icon: IconTile("bell.badge.fill", color: .systemRed), accessory: reminderSwitch), separatorInset: 48)
        reminder.add(formRow("Ask", icon: IconTile("timer", color: .systemOrange), accessory: reminderDelay), separatorInset: 48)
        page.section("Record reminder", reminder)

        let setup = CardView()
        setup.add(formRow("Set up…", subtitle: "Where recordings go, which models, and the 1:30 wake.",
                          icon: IconTile("slider.horizontal.3", color: .systemBlue),
                          accessory: glassButton("Open", target: self, action: #selector(setupClicked))), separatorInset: 48)
        setup.add(formRow("More settings…", subtitle: "Schedule, audio, Claude, and when transcripts run.",
                          icon: IconTile("ellipsis.circle.fill", color: .systemIndigo),
                          accessory: glassButton("Open", target: self, action: #selector(moreClicked))), separatorInset: 48)
        setup.add(formRow("Advanced settings…", subtitle: "Tuning for transcription, sorting and the watchdog.",
                          icon: IconTile("wrench.and.screwdriver.fill", color: .systemGray),
                          accessory: glassButton("Open", target: self, action: #selector(advancedClicked))), separatorInset: 48)
        setup.add(formRow("Check for Updates…", subtitle: "Install a newer Lectern from GitHub.",
                          icon: IconTile("arrow.down.circle.fill", color: .systemGreen),
                          accessory: glassButton("Check", target: self, action: #selector(updatesClicked))), separatorInset: 48)
        page.section("Setup", setup)

        page.section("App icon", iconPicker.card, footnote: iconPicker.footnote)

        let folders = CardView()
        folders.add(formRow("Transcripts", icon: IconTile("folder.fill", color: .systemBlue),
                            accessory: glassButton("Show", target: self, action: #selector(transcriptsClicked))), separatorInset: 48)
        folders.add(formRow("Inbox", icon: IconTile("tray.fill", color: .systemIndigo),
                            accessory: glassButton("Show", target: self, action: #selector(inboxClicked))), separatorInset: 48)
        folders.add(formRow("Log", icon: IconTile("list.bullet.rectangle.fill", color: .systemGray),
                            accessory: glassButton("Show", target: self, action: #selector(logClicked))), separatorInset: 48)
        page.section("Folders", folders)
    }

    @objc private func setupClicked() { onSetup() }
    @objc private func moreClicked() { onMore() }
    @objc private func advancedClicked() { onAdvanced() }
    @objc private func updatesClicked() { onCheckForUpdates() }

    private func syncSettings() {
        let d = UserDefaults.standard
        reminderSwitch.state = d.bool(forKey: "reminderOn") ? .on : .off
        reminderDelay.selectItem(at: Self.delays.firstIndex(of: d.integer(forKey: "reminderMinutes")) ?? 3)
        reminderDelay.isEnabled = d.bool(forKey: "reminderOn")
        let menuBarOn = d.bool(forKey: MenuBarPref.showKey)
        menuBarShowSwitch.state = menuBarOn ? .on : .off
        if let i = MenuBarPref.icons.firstIndex(where: { $0.id == MenuBarPref.iconID }) {
            menuBarIconPopup.selectItem(at: i)
        }
        menuBarDotSwitch.state = d.bool(forKey: MenuBarPref.dotKey) ? .on : .off
        menuBarTimeSwitch.state = d.bool(forKey: MenuBarPref.timeKey) ? .on : .off
        menuBarIconPopup.isEnabled = menuBarOn
        menuBarDotSwitch.isEnabled = menuBarOn
        menuBarTimeSwitch.isEnabled = menuBarOn
        for (key, sw) in menuBarItemSwitches {
            sw.state = d.bool(forKey: key) ? .on : .off
            sw.isEnabled = menuBarOn
        }
        syncMicInputPopup()
        syncMicVolume()
        if let i = AudioPref.qualities.firstIndex(where: { $0.id == AudioPref.quality }) {
            audioQualityPopup.selectItem(at: i)
        }
        silenceWarnSwitch.state = AudioPref.silenceWarnOn ? .on : .off
        lidCloseSwitch.state = AudioPref.lidCloseStopsOn ? .on : .off
        refreshDownloads()
        iconPicker.sync()
        guard catalog != nil else { return }
        refreshMarket()
    }

    private func refreshDownloads() {
        downloadsCard.removeAllRows()
        let ids = currentModelIds()
        let inv = readModelInventory(fast: ids.fast, accurate: ids.accurate)
        if let error = inv.error, !error.isEmpty {
            downloadsNote.stringValue = error
            downloadsCard.add(formRow("Could not read downloaded models",
                                      subtitle: "The list comes from models.py next to the pipeline."),
                              separatorInset: 48)
            return
        }
        if inv.items.isEmpty {
            downloadsNote.stringValue = "The first run of a model downloads it. Unused downloads stay until you remove them here."
            downloadsCard.add(formRow("Nothing downloaded yet",
                                      subtitle: "Draft models, the accurate pass, and speaker labels appear here after they land.",
                                      icon: IconTile("internaldrive", color: .systemGray)),
                              separatorInset: 48)
            return
        }
        downloadsNote.stringValue = "\(inv.total) downloaded. Unused models stay on disk until you remove them. A removed model downloads again the next time it is needed."
        downloadsCard.add(formRow("Downloaded", subtitle: inv.unusedBytes > 0 ? "\(inv.unused) unused" : "Every download is in use",
                                  icon: IconTile("internaldrive.fill", color: .systemBlue),
                                  accessory: valueLabel(inv.total)),
                          separatorInset: 48)
        for item in inv.items {
            var accessory: NSView = valueLabel(item.size)
            if item.canRemove {
                let remove = glassButton("Remove", role: .destructive, size: .small, target: self, action: #selector(removeDownloaded(_:)))
                remove.identifier = NSUserInterfaceItemIdentifier(item.id)
                accessory = hstack([valueLabel(item.size), remove], spacing: 8)
            }
            downloadsCard.add(formRow(item.name, subtitle: "\(item.role) · \(item.status)",
                                      icon: IconTile(item.canRemove ? "externaldrive" : "checkmark.circle.fill",
                                                     color: item.canRemove ? .systemOrange : .systemGreen),
                                      accessory: accessory),
                              separatorInset: 48)
        }
        if inv.unusedBytes > 0 {
            downloadsCard.add(formRow("Unused downloads", subtitle: "Free \(inv.unused) without changing the models in use.",
                                      icon: IconTile("trash", color: .systemRed),
                                      accessory: glassButton("Remove unused", role: .destructive, target: self, action: #selector(removeUnusedDownloads))),
                              separatorInset: 48)
        }
    }

    private func confirmRemove(_ title: String, _ detail: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    @objc private func removeDownloaded(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        guard confirmRemove("Remove this download?",
                            "The files leave this Mac. The next run downloads them again if that model is selected.") else { return }
        let ids = currentModelIds()
        let result = runModelsPy(["remove", id] + modelInventoryArgs(fast: ids.fast, accurate: ids.accurate))
        if !result.ok {
            let alert = NSAlert()
            alert.messageText = "Could not remove the download"
            alert.informativeText = result.error
            alert.runModal()
        }
        refreshDownloads()
    }

    @objc private func removeUnusedDownloads() {
        let ids = currentModelIds()
        let inv = readModelInventory(fast: ids.fast, accurate: ids.accurate)
        guard inv.unusedBytes > 0 else { return }
        guard confirmRemove("Remove unused downloads?",
                            "This frees \(inv.unused). Models in use stay. A removed model downloads again the next time it is needed.") else { return }
        let result = runModelsPy(["prune"] + modelInventoryArgs(fast: ids.fast, accurate: ids.accurate))
        if !result.ok {
            let alert = NSAlert()
            alert.messageText = "Could not remove unused downloads"
            alert.informativeText = result.error
            alert.runModal()
        }
        refreshDownloads()
    }

    @objc private func toggleReminder() {
        UserDefaults.standard.set(reminderSwitch.state == .on, forKey: "reminderOn")
        syncSettings()
    }

    @objc private func toggleMenuBarShow() {
        UserDefaults.standard.set(menuBarShowSwitch.state == .on, forKey: MenuBarPref.showKey)
        onMenuBarChange()
        syncSettings()
    }

    @objc private func pickMenuBarIcon() {
        let id = menuBarIconPopup.selectedItem?.representedObject as? String ?? "mic"
        UserDefaults.standard.set(id, forKey: MenuBarPref.iconKey)
        onMenuBarChange()
    }

    @objc private func toggleMenuBarDot() {
        UserDefaults.standard.set(menuBarDotSwitch.state == .on, forKey: MenuBarPref.dotKey)
        onMenuBarChange()
        syncSettings()
    }

    @objc private func toggleMenuBarTime() {
        UserDefaults.standard.set(menuBarTimeSwitch.state == .on, forKey: MenuBarPref.timeKey)
        onMenuBarChange()
        syncSettings()
    }

    @objc private func toggleMenuBarItem(_ sender: NSSwitch) {
        guard let key = sender.identifier?.rawValue else { return }
        UserDefaults.standard.set(sender.state == .on, forKey: key)
        onMenuBarChange()
    }

    @objc private func pickDelay() {
        UserDefaults.standard.set(Self.delays[reminderDelay.indexOfSelectedItem], forKey: "reminderMinutes")
        onDelayChange()
    }

    /// Connected inputs, plus Automatic. A stored choice that is unplugged stays stored and the popup shows Automatic.
    private func syncMicInputPopup() {
        let devices = MicInput.devices().sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let uids = [""] + devices.map(\.uid)
        if uids != micInputUIDs {
            micInputUIDs = uids
            micInputPopup.removeAllItems()
            micInputPopup.addItem(withTitle: "Automatic")
            micInputPopup.lastItem?.representedObject = ""
            for d in devices {
                micInputPopup.addItem(withTitle: d.name)
                micInputPopup.lastItem?.representedObject = d.uid
            }
        }
        let chosen = MicInput.chosenUID()
        if let i = micInputPopup.itemArray.firstIndex(where: { ($0.representedObject as? String) == chosen }) {
            micInputPopup.selectItem(at: i)
        } else {
            micInputPopup.selectItem(at: 0)
        }
    }

    @objc private func pickMicInput() {
        MicInput.setChosenUID(micInputPopup.selectedItem?.representedObject as? String ?? "")
        syncMicVolume()
    }

    private func syncMicVolume() {
        if let volume = MicInput.inputVolume(), MicInput.inputVolumeSettable() {
            micVolumeSlider.isEnabled = true
            micVolumeSlider.floatValue = volume
            micVolumeLabel.stringValue = "\(Int((volume * 100).rounded()))%"
        } else {
            micVolumeSlider.isEnabled = false
            micVolumeLabel.stringValue = "—"
        }
    }

    @objc private func changeMicVolume() {
        MicInput.setInputVolume(micVolumeSlider.floatValue)
        micVolumeLabel.stringValue = "\(Int((micVolumeSlider.floatValue * 100).rounded()))%"
    }

    @objc private func pickAudioQuality() {
        let id = audioQualityPopup.selectedItem?.representedObject as? String ?? "standard"
        UserDefaults.standard.set(id, forKey: AudioPref.qualityKey)
    }

    @objc private func toggleSilenceWarn() {
        UserDefaults.standard.set(silenceWarnSwitch.state == .on, forKey: AudioPref.silenceKey)
    }

    @objc private func toggleLidClose() {
        UserDefaults.standard.set(lidCloseSwitch.state == .on, forKey: AudioPref.lidKey)
    }

    // MARK: filling and showing

    /// Fill the window from a status just read (it can take a moment, so that happens off the main thread).
    func fill(_ s: PipelineStatus) {
        lastStatus = s
        fillOverview(s)
        fillLectures(s)
        fillSchedule()
        syncSettings()
    }

    private func refresh() {
        DispatchQueue.global(qos: .userInitiated).async {
            let s = readPipelineStatus()
            DispatchQueue.main.async { self.fill(s) }
        }
    }

    func show(_ page: Page? = nil) {
        if !window.isVisible {
            fill(PipelineStatus(health: ["Checking…"]))
            if !window.setFrameUsingName("LecternMain") { window.center() }
        }
        if let page { select(page) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.refresh() }
        liveTimer?.invalidate()
        liveTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.updateLive() }
    }

    /// Rebuild after something the app did, such as an accurate pass starting or finishing.
    func noteChange() {
        guard window.isVisible else { return }
        refresh()
    }

    func windowWillClose(_: Notification) {
        timer?.invalidate(); timer = nil
        liveTimer?.invalidate(); liveTimer = nil
    }

    /// Self-test: every piece of text on every page, and pictures (no screen-recording permission needed):
    /// `image` is the window on its first page, and next to it one PNG per page.
    func dump(toText text: URL, image: URL) {
        var lines: [String] = []
        func walk(_ v: NSView) {
            if v.isHidden { return }
            if let t = v as? NSTextField { lines.append(t.stringValue); return }
            if let b = v as? NSPopUpButton { lines.append("[popup] \(b.titleOfSelectedItem ?? "")"); return }
            if let b = v as? NSButton {
                if !b.title.isEmpty { lines.append(b.title) }
                else if let tip = b.toolTip, !tip.isEmpty { lines.append(tip) }
                return
            }
            v.subviews.forEach(walk)
        }
        for p in Page.allCases {
            if p == .lectures { lines.append(contentsOf: recordings.dumpLines()); continue }
            walk(pages[p]!.column)
        }
        try? lines.joined(separator: "\n").write(to: text, atomically: true, encoding: .utf8)
        // Off screen this draws on a white canvas without the window's background, so draw it light (dark mode's white
        // text would vanish). The colours are the system's own and follow the real window's appearance.
        window.appearance = NSAppearance(named: .aqua)
        func png(_ view: NSView, _ url: URL) {
            view.layoutSubtreeIfNeeded()
            view.layoutSubtreeIfNeeded()   // wrapping labels settle on the second pass
            guard view.bounds.width > 1, view.bounds.height > 1,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
                NSColor.windowBackgroundColor.setFill()
                view.bounds.fill()
            }
            NSGraphicsContext.restoreGraphicsState()
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
        let first = current
        for p in Page.allCases {
            select(p)
            window.contentView?.layoutSubtreeIfNeeded()
            if p == .lectures {
                png(recordings, image.deletingLastPathComponent().appendingPathComponent("page-lectures.png"))
            } else {
                let doc = pages[p]!.scroll.documentView!
                png(doc, image.deletingLastPathComponent().appendingPathComponent("page-\(p.title.lowercased()).png"))
            }
        }
        select(first)
        png(window.contentView!, image)
    }

    /// Lander demo: pick a class on the Overview card, then Record or Stop, the same as a click.
    func demoChooseClass(_ name: String) {
        if classPopup.indexOfItem(withTitle: name) >= 0 { classPopup.selectItem(withTitle: name) }
    }
    func demoRecord() { recordFromCard() }
    func demoStop() { stopClicked() }
    func demoScrollTop() {
        guard current != .lectures, let doc = pages[current]?.scroll.documentView else { return }
        doc.scroll(.zero)
        pages[current]?.scroll.reflectScrolledClipView(pages[current]!.scroll.contentView)
    }
}

/// The dashed area on the Schedule page that takes a dropped timetable.
final class DropZone: DropView {
    private var hovering = false
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let op = super.draggingEntered(sender)
        hovering = op != []
        needsDisplay = true
        return op
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { hovering = false; needsDisplay = true }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        hovering = false
        needsDisplay = true
        return super.performDragOperation(sender)
    }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: CardView.radius, yRadius: CardView.radius)
        (hovering ? NSColor.controlAccentColor.withAlphaComponent(0.10) : NSColor.labelColor.withAlphaComponent(0.025)).setFill()
        path.fill()
        path.lineWidth = 1.5
        path.setLineDash([6, 4], count: 2, phase: 0)
        (hovering ? NSColor.controlAccentColor : NSColor.tertiaryLabelColor).setStroke()
        path.stroke()
    }
}

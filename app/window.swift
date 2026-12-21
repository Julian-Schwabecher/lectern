// The Lectern window: a sidebar of pages (Overview, Jobs, Lectures, Schedule, Dictionary, Models, Integrations, Settings) beside scrolling
// grouped cards, with Record in the toolbar. Overview is the hub: record, drop a file, and see what is in flight.
// Jobs lists what is processing now, what is waiting, and what failed. Lectures is a recording view: the list, and the transcript to read.
// On macOS 26 and later the sidebar and toolbar are Liquid Glass.
// What it shows comes from the pipeline's own files (readPipelineStatus) and from the app (live, the hooks below);
// it writes only the settings it shows (reminder, audio, menu bar, hotkey, model choice).
import Cocoa

final class LinkButton: NSButton { var url: URL? }

/// The window accepts a file dropped on it: a recording for the Inbox, or a schedule.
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
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else { return false }
        for url in urls { onDrop(url) }
        return true
    }
}

enum Page: Int, CaseIterable {
    case overview, jobs, lectures, schedule, dictionary, models, integrations, settings
    var title: String { ["Overview", "Jobs", "Lectures", "Schedule", "Dictionary", "Models", "Integrations", "Settings"][rawValue] }
    var symbol: String { ["waveform", "list.bullet.rectangle", "doc.text", "calendar", "character.book.closed", "cpu", "puzzlepiece.extension", "gearshape"][rawValue] }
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
        let maxWidth: CGFloat = page == .overview ? 780 : 640
        NSLayoutConstraint.activate([
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            column.topAnchor.constraint(equalTo: doc.topAnchor, constant: 18),
            column.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -28),
            column.centerXAnchor.constraint(equalTo: doc.centerXAnchor),
            column.widthAnchor.constraint(lessThanOrEqualToConstant: maxWidth),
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
    private var draftToast: NSView?
    /// The live draft line the Jobs page shows, or nil when it was filled while nothing was recording.
    private var jobsLiveDraft: String?
    var onDraftToastOpen: () -> Void = {}
    var onDraftToastClose: () -> Void = {}
    var onWindowClosed: () -> Void = {}
    var onWindowShown: () -> Void = {}
    // Overview, kept so the live parts update every second without a rebuild
    private let heroIcon = NSImageView()
    private let heroTitle = label("", size: 17, weight: .semibold)
    private let heroDetail = wrappingLabel("", color: .secondaryLabelColor)
    private var heroDetailWidth: NSLayoutConstraint?
    private let recordCard = CardView()
    private let classPopup = NSPopUpButton()
    private var recordItem: NSToolbarItem?
    private var recordingShown: Bool?
    /// Overview's accurate-pass row and hero follow a running job without waiting for the 15 s refresh.
    private var accurateShown: Bool?
    private var messageShown: String?
    /// The Schedule page's class list. Open until the header is clicked; a refresh keeps that choice.
    private var classListOpen = true
    /// The Integrations Canvas class list. Open until the header is clicked; a refresh keeps that choice.
    private var canvasClassListOpen = true
    // Canvas, kept across the 15 s refresh so a pasted token is not wiped.
    private let canvasURLField = NSTextField()
    private let canvasTokenField = NSSecureTextField()
    private var canvasBusy = false
    private var canvasNote = ""
    /// Kept across a Schedule rebuild: NSSecureTextField drops its value when it leaves the view.
    private var canvasURLDraft = ""
    private var canvasTokenDraft = ""
    private var dictionaryBusy = false
    private var dictionaryNote = ""
    // Transfer assistant, kept across the 15 s refresh so a source or preview is not wiped.
    private var transferSource = "auto"
    private var transferPaths: [URL] = []
    private var transferPlan: TransferPlan?
    private var transferBusy = false
    private var transferNote = ""
    private var transferReport = ""
    private let transferSourcePopup = NSPopUpButton()
    // Settings and Models, built once. Cheap controls sync on every visit; cards rebuild only when their inputs change.
    /// Last Models rebuild: model choice, cloud clients, naming scheme, and download inputs.
    private var lastModelsRebuildKey: String?
    private var lastModelsRestKey: String?
    /// Last Settings rebuild: the naming scheme card.
    private var lastSettingsRebuildKey: String?
    /// Self-test dumps fill every page, including the hidden Models and Settings cards.
    private var fillingAllPages = false
    private let reminderSwitch = NSSwitch()
    private let reminderDelay = NSPopUpButton()
    private let menuBarShowSwitch = NSSwitch()
    private let menuBarIconPopup = NSPopUpButton()
    private let menuBarDotSwitch = NSSwitch()
    private let menuBarTimeSwitch = NSSwitch()
    private var menuBarEditorWindow: MenuBarEditorWindow?
    private let schemeCard = CardView()
    private let schemeNote = wrappingLabel(" ", size: 11, color: .secondaryLabelColor)
    private let schemePopup = NSPopUpButton()
    private let schemeAddPopup = NSPopUpButton()
    private let settingsSchemeCard = CardView()
    private let settingsSchemeNote = wrappingLabel(" ", size: 11, color: .secondaryLabelColor)
    private let settingsSchemePopup = NSPopUpButton()
    private let settingsSchemeAddPopup = NSPopUpButton()
    private var namingSchemeWindow: NamingSchemeEditorWindow?
    private let micInputPopup = NSPopUpButton()
    private var micInputUIDs: [String] = []
    private let micVolumeSlider = NSSlider(value: 0.5, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let micVolumeLabel = valueLabel("—")
    private let audioQualityPopup = NSPopUpButton()
    private let hotkeyButton = HotkeyRecorderButton()
    private let hotkeyClearButton = glassButton("Clear", target: nil, action: nil)
    private let hotkeyNote = wrappingLabel(" ", size: 11, color: .secondaryLabelColor)
    private var hotkeyError = ""
    private let catalog: ModelCatalog?
    private let specNote = wrappingLabel(" ", size: 12, color: .secondaryLabelColor)
    private let recommendCard = CardView()
    private let draftMarket = CardView()
    private let accurateMarket = CardView()
    /// Marketplace rows already on screen. A later refresh reuses them unless the catalog's ids or names changed.
    private var draftMarketRows: [MarketRow] = []
    private var accurateMarketRows: [MarketRow] = []
    private var draftMarketKey: [String] = []
    private var accurateMarketKey: [String] = []
    private let modelNote = wrappingLabel(" ", size: 11, color: .secondaryLabelColor)
    private let downloadsCard = CardView()
    private let downloadsNote = wrappingLabel(" ", size: 11, color: .secondaryLabelColor)
    /// Last models.py inventory. A Models or Settings click paints this immediately.
    private var lastModelInventory: ModelInventory?
    private var modelInventoryEpoch = 0
    private var modelInventoryApplied = 0
    private let namerCard = CardView()
    private let namerNote = wrappingLabel(" ", size: 11, color: .secondaryLabelColor)
    private var namerBusy = false
    private let cloudAssignCard = CardView()
    private let cloudClientsCard = CardView()
    private let cloudNote = wrappingLabel(" ", size: 11, color: .secondaryLabelColor)
    private let cloudDraftPopup = NSPopUpButton()
    private let cloudAccuratePopup = NSPopUpButton()
    private let iconPicker = AppIconPicker()
    private static let delays = [0, 2, 5, 10, 15]
    private static let recordID = NSToolbarItem.Identifier("record")
    private static let refreshID = NSToolbarItem.Identifier("refresh")

    /// What only the app knows: the recording in progress, its last message, the next class.
    var live: () -> (recording: String, message: String, next: String) = { ("", "", "") }
    /// Classes still ahead, soonest first. Overview lists today's and Records one by name.
    var upcomingSlots: () -> [ClassSlot] = { [] }
    /// Timetable slots from this calendar month and the previous one that ended with no matching recording.
    /// Called on the main thread for a snapshot of the timetable; the closure it returns reads the library.
    var missedWork: () -> (() -> [ClassSlot]) = { { [] } }
    private var missedList: [ClassSlot] = []
    private var refreshCount = 0
    private var missedScanning = false
    private var missedScanWanted = false
    /// Month shown in the Missed calendar. Nil means the current month, or the month of the latest miss.
    private var missedMonth: Date?
    private var missedDay: Date?
    var onAddMissedRecording: (ClassSlot) -> Void = { _ in }
    var onMissedFile: (URL, ClassSlot) -> Void = { _, _ in }
    /// How far the live draft has got while a lecture is recording.
    var liveDraftLine: () -> String = { "" }
    var onDelayChange: () -> Void = {}
    var onMenuBarChange: () -> Void = {}
    var onHotKeyPause: () -> Void = { RecordHotKeyCenter.shared.pause() }
    var onHotKeyResume: () -> Void = { RecordHotKeyCenter.shared.resume() }
    var scheduleSummary: () -> String = { "Calendar" }
    var hasUpload: () -> Bool = { false }
    var onUpload: () -> Void = {}
    var onPaste: () -> Void = {}
    var onUseCalendar: () -> Void = {}
    var onShowSchedule: () -> Void = {}
    var onGoogleCalendar: () -> Void = {}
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
    var onAddSlides: () -> Void = {}
    var recordingSlides: () -> String = { "" }
    var onSetup: () -> Void = {}
    var onReplayOnboarding: () -> Void = {}
    var onMore: () -> Void = {}
    var onAdvanced: () -> Void = {}
    var onCheckForUpdates: () -> Void = {}
    var onFactoryReset: () -> Void = {}
    var onRunAccurate: () -> Void = {}
    var accurateRunning: () -> Bool = { false }
    var onOpenTranscripts: () -> Void = {}
    var onOpenInbox: () -> Void = {}
    var onOpenLog: () -> Void = {}
    var onReveal: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }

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
        window.autorecalculatesKeyViewLoop = true   // pages are rebuilt while the window is up
        for p in Page.allCases { pages[p] = PageView(p) }
        heroIcon.widthAnchor.constraint(equalToConstant: 36).isActive = true
        buildModels()
        buildSettings()
        buildCanvasFields()
        buildTransferFields()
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

    /// Shows a page (the sidebar, ⌘1…⌘8, Settings… in the app menu).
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
        fillVisiblePage()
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
        let recording = !l.recording.isEmpty
        let upcoming = upcomingSlots()
        let next = upcoming.first

        // Now: recording, a problem, the next class, or that everything is fine.
        let checking = s.health == ["Checking…"]
        let symbol: String
        let tint: NSColor
        if recording {
            symbol = "record.circle.fill"; tint = .systemRed
            heroTitle.stringValue = "Recording"
        } else if checking {
            symbol = "hourglass"; tint = .secondaryLabelColor
            heroTitle.stringValue = "Checking…"
        } else if !s.allGood {
            symbol = "exclamationmark.triangle.fill"; tint = .systemOrange
            heroTitle.stringValue = "Needs attention"
        } else if let job = s.currentJob {
            symbol = job.kind == "accurate" ? "sparkles" : "doc.badge.clock.fill"
            tint = job.kind == "accurate" ? .systemPurple : .systemOrange
            let stage = jobStageTitle(job.stage)
            heroTitle.stringValue = stage.isEmpty ? (job.kind == "accurate" ? "Accurate pass" : "Drafting transcript") : stage
        } else if s.fastRunning || s.accurateRunning || accurateRunning() {
            symbol = s.accurateRunning || accurateRunning() ? "sparkles" : "doc.badge.clock.fill"
            tint = s.accurateRunning || accurateRunning() ? .systemPurple : .systemOrange
            heroTitle.stringValue = s.accurateRunning || accurateRunning() ? "Accurate pass" : "Drafting transcript"
        } else if next != nil {
            symbol = "calendar"; tint = .systemRed
            heroTitle.stringValue = next!.className.isEmpty ? "Next class" : next!.className
        } else {
            symbol = "checkmark.circle.fill"; tint = .systemGreen
            heroTitle.stringValue = "All good"
        }
        heroIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 30, weight: .regular))
        heroIcon.contentTintColor = tint
        var lines: [String] = []
        if recording {
            lines.append(l.recording)
            let drafted = liveDraftLine()
            if !drafted.isEmpty { lines.append(drafted) }
        } else if checking {
            lines = []
        } else if !s.allGood {
            lines = s.health
            if let job = s.currentJob {
                let stage = jobStageTitle(job.stage)
                lines.append(stage.isEmpty ? jobDisplayName(job.name) : "\(jobDisplayName(job.name)) · \(stage)")
            }
        } else if let job = s.currentJob {
            lines.append(jobDisplayName(job.name))
            if !job.detail.isEmpty { lines.append(job.detail) }
            // The Record button next to this is for the next class, so say which one that is.
            if let next, !next.className.isEmpty { lines.append("Next: \(l.next.isEmpty ? next.label : l.next)") }
        } else if s.fastRunning {
            lines.append("The draft pass is running.")
        } else if s.accurateRunning || accurateRunning() {
            lines.append("The accurate pass is running.")
        } else if let next {
            lines.append(l.next.isEmpty ? next.label : l.next)
        }
        if !l.message.isEmpty { lines.append(l.message) }
        if lines.isEmpty {
            if let last = s.lectures.first {
                lines = ["Last lecture: \(last.title)"]
            } else {
                lines = [s.allGood ? "Recordings are transcribed as they come in." : ""]
            }
        } else if s.allGood, !recording, s.currentJob == nil, !s.fastRunning, !s.accurateRunning,
                  let last = s.lectures.first, next == nil {
            lines.append("Last lecture: \(last.title)")
        }
        heroDetail.stringValue = lines.joined(separator: "\n")
        heroDetail.identifier = recording ? .init("elapsed") : nil
        heroDetail.textColor = recording || (!s.allGood && !checking) ? .labelColor : .secondaryLabelColor
        let heroText = vstack([heroTitle, heroDetail], spacing: 3)
        heroIcon.setContentHuggingPriority(.required, for: .horizontal)
        heroIcon.setContentCompressionResistancePriority(.required, for: .horizontal)
        heroText.setContentHuggingPriority(.defaultLow, for: .horizontal)
        heroText.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        heroTitle.lineBreakMode = .byTruncatingTail
        heroTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var heroBits: [NSView] = [heroIcon, heroText]
        var heroRecord: NSButton?
        if !recording, !checking, s.allGood, let next, !next.className.isEmpty {
            let rec = glassButton("Record", symbol: "record.circle", role: .destructive, target: self, action: #selector(recordNextClicked))
            rec.identifier = .init(next.className)
            rec.setContentHuggingPriority(.required, for: .horizontal)
            rec.setContentCompressionResistancePriority(.required, for: .horizontal)
            heroRecord = rec
            heroBits.append(spacer())
            heroBits.append(rec)
        }
        let hero = hstack(heroBits, spacing: 14, align: .top)
        hero.distribution = .fill
        // Title and detail take whatever is left after the icon and, when it is there, the Record button.
        let iconWidth = max(heroIcon.intrinsicContentSize.width, heroIcon.fittingSize.width)
        var reserved = (iconWidth > 0 ? iconWidth : 30) + 14
        if let rec = heroRecord {
            rec.layoutSubtreeIfNeeded()
            var buttonWidth = max(rec.intrinsicContentSize.width, rec.fittingSize.width)
            if buttonWidth <= 0 {
                rec.sizeToFit()
                buttonWidth = rec.frame.width
            }
            reserved += 28 + buttonWidth
        }
        heroText.widthAnchor.constraint(equalTo: hero.widthAnchor, constant: -reserved).isActive = true
        heroDetailWidth?.isActive = false
        heroDetailWidth = heroDetail.widthAnchor.constraint(equalTo: heroText.widthAnchor)
        heroDetailWidth?.isActive = true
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
        let flight = CardView()
        if let job = s.currentJob {
            let stage = jobStageTitle(job.stage)
            let row = formRow(jobDisplayName(job.name),
                              subtitle: stage.isEmpty ? "Processing" : stage,
                              icon: IconTile(job.kind == "accurate" ? "sparkles" : "doc.badge.clock.fill",
                                             color: job.kind == "accurate" ? .systemPurple : .systemOrange),
                              accessory: valueLabel("Jobs"))
            flight.add(clickableRow(row) { [weak self] in self?.select(.jobs) }, separatorInset: 48)
        } else if s.fastRunning || s.accurateRunning || accurateRunning() {
            let accurate = s.accurateRunning || accurateRunning()
            let row = formRow(accurate ? "Accurate pass" : "Draft pass",
                              subtitle: "Processing",
                              icon: IconTile(accurate ? "sparkles" : "doc.badge.clock.fill",
                                             color: accurate ? .systemPurple : .systemOrange),
                              accessory: valueLabel("Jobs"))
            flight.add(clickableRow(row) { [weak self] in self?.select(.jobs) }, separatorInset: 48)
        }
        flight.add(clickableRow(formRow("Inbox", icon: IconTile("tray.fill", color: .systemIndigo),
                                        accessory: valueLabel(s.inbox == 0 ? "Empty" : "\(s.inbox) waiting"))) { [weak self] in
            self?.select(.jobs)
        }, separatorInset: 48)
        flight.add(clickableRow(formRow("Drafts", icon: IconTile("doc.badge.clock.fill", color: .systemOrange),
                                        accessory: valueLabel(s.drafts == 0 ? "None waiting" : "\(s.drafts) waiting for the accurate pass"))) { [weak self] in
            self?.select(.jobs)
        }, separatorInset: 48)
        if !s.failed.isEmpty {
            let failed = formRow("Failed", icon: IconTile("exclamationmark.triangle.fill", color: .systemRed),
                                 accessory: valueLabel(s.failed.count == 1 ? "1 recording" : "\(s.failed.count) recordings"))
            flight.add(clickableRow(failed) {
                NSWorkspace.shared.open(meetingsDir.appendingPathComponent("Failed"))
            }, separatorInset: 48)
        }
        flight.add(formRow("Accurate pass", icon: IconTile("sparkles", color: s.hostDown ? .systemRed : .systemPurple),
                           accessory: valueLabel(accurate)), separatorInset: 48)
        flight.add(formRow("Last run", icon: IconTile("clock.fill", color: .systemGray),
                           accessory: valueLabel(s.lastRun.map { ago($0) } ?? "Never")), separatorInset: 48)
        page.section("In flight", flight)

        let today = CardView()
        let cal = Calendar.current
        let todays = upcoming.filter { cal.isDateInToday($0.start) }
        if todays.isEmpty {
            today.add(formRow("No classes left today",
                              subtitle: l.next.isEmpty ? "None in the next 14 days" : "Next: \(l.next)",
                              icon: IconTile("calendar", color: .systemRed)), separatorInset: 48)
        } else {
            for slot in todays {
                let rec = glassButton("Record", symbol: "record.circle", role: .destructive, target: self, action: #selector(recordSlotClicked(_:)))
                rec.identifier = .init(slot.className)
                rec.isEnabled = !recording && !slot.className.isEmpty
                today.add(formRow(slot.className.isEmpty ? slot.course : slot.className,
                                  subtitle: slot.label,
                                  icon: IconTile(slot.isEvent ? "star.fill" : "book.closed.fill", color: .systemBlue),
                                  accessory: rec), separatorInset: 48, minHeight: 48)
            }
        }
        let schedule = glassButton("Schedule", symbol: "calendar", target: self, action: #selector(openScheduleClicked))
        today.add(formRow("Class times", subtitle: scheduleSummary(),
                          icon: IconTile("calendar", color: .systemOrange), accessory: schedule), separatorInset: 48)
        page.section("Today", today)

        if let missed = missedSection(footnote: "Days with no recording this month. Add a classmate's file, or drop one on Overview.") {
            page.section("Missed", missed.card, footnote: missed.footnote)
        }

        let drop = DropZone()
        drop.onDrop = { [weak self] url in self?.onFile(url) }
        let hint = wrappingLabel("Audio or video goes into the Inbox. A photo, PDF, or calendar file is read as a timetable.", size: 12, color: .secondaryLabelColor)
        hint.alignment = .center
        let dropText = vstack([NSImageView(image: NSImage(systemSymbolName: "square.and.arrow.down",
                                                          accessibilityDescription: nil)!.withSymbolConfiguration(.init(pointSize: 22, weight: .light))!),
                               label("Drop a recording here", weight: .medium), hint], spacing: 6, align: .centerX)
        dropText.translatesAutoresizingMaskIntoConstraints = false
        drop.addSubview(dropText)
        NSLayoutConstraint.activate([
            dropText.centerXAnchor.constraint(equalTo: drop.centerXAnchor),
            dropText.centerYAnchor.constraint(equalTo: drop.centerYAnchor),
            dropText.widthAnchor.constraint(lessThanOrEqualTo: drop.widthAnchor, constant: -40),
            drop.heightAnchor.constraint(equalToConstant: 130),
        ])
        page.add(drop, after: 12)
        drop.widthAnchor.constraint(equalTo: page.column.widthAnchor).isActive = true

        let run = glassButton(accurateRunning() ? "Accurate pass running…" : "Run accurate pass now", symbol: "bolt.fill",
                              target: self, action: #selector(runAccurateClicked))
        run.isEnabled = !accurateRunning()
        let actions = hstack([glassButton("Transcripts", symbol: "folder", target: self, action: #selector(transcriptsClicked)),
                              glassButton("Inbox", symbol: "tray", target: self, action: #selector(inboxClicked)),
                              glassButton("Log", symbol: "list.bullet.rectangle", target: self, action: #selector(logClicked)),
                              spacer(), run], spacing: 8)
        page.add(actions)
    }

    // MARK: jobs

    /// What is processing now, what is waiting, and what failed.
    private func fillJobs(_ s: PipelineStatus) {
        let page = pages[.jobs]!
        page.clear()
        let l = live()
        let recording = !l.recording.isEmpty
        let currentNames = Set(s.currentJobs.map { jobDisplayName($0.name) })
        jobsLiveDraft = recording ? liveDraftLine() : nil

        let now = CardView()
        var nowRows = 0
        if recording {
            let drafted = liveDraftLine()
            let elapsed = valueLabel(l.recording)
            elapsed.identifier = .init("elapsed")
            now.add(formRow("Live draft",
                            subtitle: drafted.isEmpty ? "Transcribing finished stretches while the class is going." : drafted,
                            icon: IconTile("waveform", color: .systemTeal),
                            accessory: elapsed), separatorInset: 48, minHeight: 48)
            nowRows += 1
        }
        for job in s.currentJobs {
            let kind = job.kind == "accurate" ? "Accurate pass" : "Draft"
            let started = job.started.map { "Started \(ago($0))" } ?? "Running"
            let stage = jobStageTitle(job.stage)
            now.add(formRow(jobDisplayName(job.name),
                            subtitle: "\(kind) · \(started)",
                            icon: IconTile(job.kind == "accurate" ? "sparkles" : "doc.badge.clock.fill",
                                           color: job.kind == "accurate" ? .systemPurple : .systemOrange),
                            accessory: valueLabel(stage.isEmpty ? "Processing" : stage)), separatorInset: 48, minHeight: 48)
            nowRows += 1
            if !job.stages.isEmpty {
                now.add(jobSteps(job), separatorInset: 48, vertical: 10, horizontal: 14)
            }
        }
        if s.currentJobs.isEmpty, s.fastRunning {
            now.add(formRow("Draft pass", subtitle: "The transcriber is running.",
                            icon: IconTile("doc.badge.clock.fill", color: .systemOrange),
                            accessory: valueLabel("Processing")), separatorInset: 48)
            nowRows += 1
        } else if s.currentJobs.isEmpty, s.accurateRunning || accurateRunning() {
            now.add(formRow("Accurate pass", subtitle: s.host.isEmpty ? "On this Mac" : "On the GPU host (\(s.host))",
                            icon: IconTile("sparkles", color: .systemPurple),
                            accessory: valueLabel("Processing")), separatorInset: 48)
            nowRows += 1
        }
        for job in s.remoteJobs where !job.failed {
            if currentNames.contains(job.name) { continue }
            let sent = job.sent.map { "Sent \(ago($0))" } ?? "Accurate pass"
            now.add(formRow(job.name, subtitle: sent,
                            icon: IconTile("sparkles", color: .systemPurple),
                            accessory: valueLabel("On the GPU host")), separatorInset: 48, minHeight: 48)
            nowRows += 1
        }
        if nowRows == 0 {
            now.add(formRow("Nothing is processing",
                            subtitle: "A recording shows up here while its draft or the accurate pass is running.",
                            icon: IconTile("checkmark.circle.fill", color: .systemGreen)), separatorInset: 48)
        }
        page.section("Now", now)

        let waiting = CardView()
        var waitRows = 0
        for item in s.inboxItems {
            let name = URL(fileURLWithPath: item.name).lastPathComponent
            if s.currentJobs.contains(where: { $0.kind == "draft" && jobDisplayName($0.name) == jobDisplayName(item.name) }) { continue }
            let arrived = item.when.map { "Arrived \(ago($0))" } ?? "In the Inbox"
            waiting.add(clickableRow(formRow(name, subtitle: arrived,
                                             icon: IconTile("tray.fill", color: .systemIndigo),
                                             accessory: valueLabel("Waiting"))) { [weak self] in self?.onOpenInbox() },
                        separatorInset: 48)
            waitRows += 1
        }
        let written = s.draftItems.isEmpty ? [:] : lecturesByDraftName(s.lectures)
        for item in s.draftItems {
            let name = jobDisplayName(item.name)
            if s.currentJobs.contains(where: { $0.kind == "accurate" && jobDisplayName($0.name) == name }) { continue }
            if s.remoteJobs.contains(where: { !$0.failed && $0.name == name }) { continue }
            let age = item.when.map { "Draft \(ago($0))" } ?? "Waiting for the accurate pass"
            let lecture = written[draftNameKey(item.name)]
            let row = formRow(lecture?.title ?? name, subtitle: age,
                              icon: IconTile("doc.badge.clock.fill", color: .systemOrange),
                              accessory: valueLabel("Accurate pass"))
            if let lecture {
                waiting.add(clickableRow(row) { [weak self] in self?.openLecture(lecture.json) }, separatorInset: 48)
            } else {
                waiting.add(row, separatorInset: 48)
            }
            waitRows += 1
        }
        if waitRows > 0 {
            page.section("Waiting", waiting)
        }

        if !s.failed.isEmpty || s.remoteJobs.contains(where: \.failed) {
            let failed = CardView()
            for name in s.failed {
                failed.add(clickableRow(formRow(name, subtitle: "Moved to Failed",
                                                icon: IconTile("exclamationmark.triangle.fill", color: .systemRed),
                                                accessory: valueLabel("Failed"))) {
                    NSWorkspace.shared.open(meetingsDir.appendingPathComponent("Failed"))
                }, separatorInset: 48)
            }
            for job in s.remoteJobs where job.failed {
                failed.add(formRow(job.name, subtitle: "The GPU host did not finish this lecture.",
                                   icon: IconTile("exclamationmark.triangle.fill", color: .systemRed),
                                   accessory: valueLabel("Failed")), separatorInset: 48)
            }
            page.section("Failed", failed)
        }
    }

    /// A thin bar and a quiet step list, the way Software Update and Finder show a transfer.
    private func jobSteps(_ job: PipelineStatus.CurrentJob) -> NSView {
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

        let steps = NSStackView()
        steps.orientation = .vertical
        steps.alignment = .leading
        steps.spacing = 5
        for (i, id) in job.stages.enumerated() {
            let symbol = i < current ? "checkmark" : i == current ? "circle.fill" : "circle"
            let image = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!)
            image.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
            image.contentTintColor = i < current ? .secondaryLabelColor : i == current ? .controlAccentColor : .tertiaryLabelColor
            image.translatesAutoresizingMaskIntoConstraints = false
            image.widthAnchor.constraint(equalToConstant: 14).isActive = true
            let title = label(jobStageTitle(id), size: 12,
                              weight: i == current ? .medium : .regular,
                              color: i <= current ? .labelColor : .secondaryLabelColor)
            var bits: [NSView] = [image, title]
            if i == current, !job.detail.isEmpty {
                bits.append(label(job.detail, size: 11, color: .secondaryLabelColor))
            }
            steps.addArrangedSubview(hstack(bits, spacing: 6))
        }
        let block = vstack([meter, steps], spacing: 10)
        block.alignment = .leading
        meter.widthAnchor.constraint(equalTo: block.widthAnchor).isActive = true
        return block
    }

    /// Open a lecture on the Lectures page.
    func openLecture(_ json: URL) {
        recordings.openLecture(json)
        select(.lectures)
        fillLectures(lastStatus)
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
        if current == .overview, let shown = recordingShown, shown != recording {
            fillOverview(lastStatus)
            return
        }
        if current == .jobs, jobsLiveDraft != (recording ? liveDraftLine() : nil) {
            fillJobs(lastStatus)
        }
        if recordingShown == recording {
            func find(_ v: NSView, id: String) -> NSTextField? {
                if let t = v as? NSTextField, t.identifier?.rawValue == id { return t }
                return v.subviews.lazy.compactMap { find($0, id: id) }.first
            }
            if recording {
                find(recordCard, id: "elapsed")?.stringValue = l.recording
                let drafted = liveDraftLine()
                find(recordCard, id: "drafted")?.stringValue = drafted.isEmpty ? "Starting…" : drafted
                if current == .jobs, let jobs = pages[.jobs]?.column {
                    find(jobs, id: "elapsed")?.stringValue = l.recording
                }
                if current == .overview, let hero = pages[.overview]?.column {
                    find(hero, id: "elapsed")?.stringValue = {
                        var lines = [l.recording]
                        if !drafted.isEmpty { lines.append(drafted) }
                        if !l.message.isEmpty { lines.append(l.message) }
                        return lines.joined(separator: "\n")
                    }()
                }
            }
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
            let drafted = liveDraftLine()
            let line = label(drafted.isEmpty ? "Starting…" : drafted, color: .secondaryLabelColor)
            line.identifier = .init("drafted")
            recordCard.add(formRow("Live draft", subtitle: "Finished stretches are transcribed while the class is still going.",
                                   icon: IconTile("waveform", color: .systemTeal), accessory: line), minHeight: 44)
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
            let slides = recordingSlides()
            let addSlides = glassButton("Add slides…", target: self, action: #selector(addSlidesClicked))
            recordCard.add(formRow("Slides", subtitle: slides.isEmpty
                                   ? "PDF or PowerPoint for this lecture. Used as extra context."
                                   : slides,
                                   accessory: addSlides), minHeight: 44)
        } else {
            let picked = classPopup.titleOfSelectedItem
            classPopup.removeAllItems()
            classPopup.addItem(withTitle: "Automatic")
            for c in classNames() { classPopup.addItem(withTitle: c) }
            let nextName = upcomingSlots().first?.className ?? ""
            if let picked, picked != "Automatic", classPopup.indexOfItem(withTitle: picked) >= 0 {
                classPopup.selectItem(withTitle: picked)
            } else if !nextName.isEmpty, classPopup.indexOfItem(withTitle: nextName) >= 0 {
                classPopup.selectItem(withTitle: nextName)
            }
            classPopup.target = nil
            if #available(macOS 26, *) { classPopup.bezelStyle = .glass; classPopup.borderShape = .capsule }
            let rec = glassButton("Record", symbol: "record.circle", role: .destructive, target: self, action: #selector(recordFromCard))
            let more = glassButton("One-off", target: self, action: #selector(recordEventFromCard))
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
            recordCard.add(formRow("System audio", subtitle: "One app playing here, such as a browser or a call. Not the microphone.",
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

    @objc private func addSlidesClicked() {
        onAddSlides()
        DispatchQueue.main.async { self.fillOverview(self.lastStatus) }
    }

    @objc private func runAccurateClicked() { onRunAccurate(); DispatchQueue.main.async { self.fillOverview(self.lastStatus) } }
    @objc private func transcriptsClicked() { onOpenTranscripts() }
    @objc private func inboxClicked() { onOpenInbox() }
    @objc private func logClicked() { onOpenLog() }
    @objc private func openScheduleClicked() { select(.schedule) }
    @objc private func recordNextClicked(_ sender: NSButton) {
        if let name = sender.identifier?.rawValue, !name.isEmpty { onRecord(name) }
        else { onRecord(nil) }
        DispatchQueue.main.async { self.updateLive() }
    }
    @objc private func recordSlotClicked(_ sender: NSButton) {
        if let name = sender.identifier?.rawValue, !name.isEmpty { onRecord(name) }
        DispatchQueue.main.async { self.updateLive() }
    }

    /// Month calendar of missed classes, plus the selected day's rows. Nil when nothing is missed.
    private func missedSection(footnote: String) -> (card: CardView, footnote: NSView)? {
        let missed = missedList
        guard !missed.isEmpty else { return nil }
        let cal = Calendar.current
        let now = Date()
        let current = startOfMonth(now)
        let earliest = missedLookbackStart(now)
        if missedMonth == nil {
            let latest = missed.map(\.start).max() ?? now
            missedMonth = startOfMonth(latest)
        }
        if let month = missedMonth {
            if month < earliest { missedMonth = earliest }
            if month > current { missedMonth = current }
        }
        let month = missedMonth ?? current
        let monthMissed = missed.filter { cal.isDate($0.start, equalTo: month, toGranularity: .month) }
        if missedDay == nil || !(cal.isDate(missedDay!, equalTo: month, toGranularity: .month)) {
            missedDay = monthMissed.map(\.start).max().map { cal.startOfDay(for: $0) }
                ?? (cal.isDate(now, equalTo: month, toGranularity: .month) ? cal.startOfDay(for: now) : month)
        }
        let card = CardView()
        card.add(missedMonthHeader(month: month, earliest: earliest, current: current), separatorInset: 14, minHeight: 36)
        card.add(missedMonthGrid(month: month, missed: monthMissed, now: now), separatorInset: 14, vertical: 10, minHeight: 180)
        let day = missedDay ?? cal.startOfDay(for: now)
        let daySlots = monthMissed.filter { cal.isDate($0.start, inSameDayAs: day) }.sorted { $0.start < $1.start }
        if daySlots.isEmpty {
            card.add(formRow(stamp(day, "EEE MMM d"),
                             subtitle: "No missed classes on this day",
                             icon: IconTile("calendar", color: .systemGray)), separatorInset: 48)
        } else {
            for slot in daySlots {
                card.add(missedRow(slot), separatorInset: 48, minHeight: 48)
            }
        }
        return (card, wrappingLabel(footnote, size: 12, color: .secondaryLabelColor))
    }

    private func missedMonthHeader(month: Date, earliest: Date, current: Date) -> NSView {
        let prev = glassButton("Previous month", symbol: "chevron.left", target: self, action: #selector(missedPrevMonth))
        prev.setAccessibilityLabel("Previous month")
        prev.isEnabled = month > earliest
        let next = glassButton("Next month", symbol: "chevron.right", target: self, action: #selector(missedNextMonth))
        next.setAccessibilityLabel("Next month")
        next.isEnabled = month < current
        let title = label(missedMonthTitle(month), size: 13, weight: .semibold)
        title.alignment = .center
        return hstack([prev, spacer(), title, spacer(), next], spacing: 8)
    }

    private func missedMonthGrid(month: Date, missed: [ClassSlot], now: Date) -> NSView {
        let cal = Calendar.current
        let missedDays = Set(missed.map { cal.startOfDay(for: $0.start) })
        let first = startOfMonth(month)
        let dayCount = cal.range(of: .day, in: .month, for: first)?.count ?? 30
        let lead = (cal.component(.weekday, from: first) - cal.firstWeekday + 7) % 7
        var weekdaySymbols = cal.veryShortWeekdaySymbols
        if cal.firstWeekday > 1 {
            weekdaySymbols = Array(weekdaySymbols[(cal.firstWeekday - 1)...] + weekdaySymbols[..<(cal.firstWeekday - 1)])
        }
        func weekRow(_ cells: [NSView]) -> NSView {
            let row = NSStackView()
            row.orientation = .horizontal
            row.distribution = .fillEqually
            row.alignment = .centerY
            row.spacing = 2
            row.translatesAutoresizingMaskIntoConstraints = false
            for cell in cells {
                cell.setContentHuggingPriority(.defaultLow, for: .horizontal)
                row.addArrangedSubview(cell)
            }
            return row
        }
        var weeks: [NSView] = [weekRow(weekdaySymbols.map { day in
            let t = label(day, size: 11, weight: .semibold, color: .secondaryLabelColor)
            t.alignment = .center
            return t
        })]
        var cells: [NSView] = Array(repeating: NSView(), count: lead)
        for day in 1...dayCount {
            guard let date = cal.date(byAdding: .day, value: day - 1, to: first) else { continue }
            cells.append(missedDayButton(date: date, day: day, missed: missedDays.contains(cal.startOfDay(for: date)),
                                         today: cal.isDateInToday(date), future: date > now && !cal.isDateInToday(date)))
        }
        while cells.count % 7 != 0 { cells.append(NSView()) }
        for i in stride(from: 0, to: cells.count, by: 7) {
            weeks.append(weekRow(Array(cells[i..<(i + 7)])))
        }
        let grid = vstack(weeks, spacing: 2, align: .centerX)
        for week in weeks {
            week.widthAnchor.constraint(equalTo: grid.widthAnchor).isActive = true
        }
        return grid
    }

    private func missedDayButton(date: Date, day: Int, missed: Bool, today: Bool, future: Bool) -> NSView {
        let b = NSButton(title: "\(day)", target: self, action: #selector(missedDayClicked(_:)))
        b.isBordered = false
        b.bezelStyle = .inline
        b.font = .systemFont(ofSize: 13, weight: today || missed ? .semibold : .regular)
        b.identifier = .init(stamp(date, "yyyy-MM-dd"))
        let selected = missedDay.map { Calendar.current.isDate($0, inSameDayAs: date) } ?? false
        if future {
            b.contentTintColor = .tertiaryLabelColor
            b.isEnabled = false
        } else if missed {
            b.contentTintColor = .systemOrange
        } else {
            b.contentTintColor = .labelColor
        }
        if selected { b.contentTintColor = .controlAccentColor }
        let mark = label(missed ? "●" : " ", size: 8, color: missed ? .systemOrange : .clear)
        mark.alignment = .center
        let stack = vstack([b, mark], spacing: 0, align: .centerX)
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    @objc private func missedPrevMonth() {
        let month = missedMonth ?? startOfMonth(Date())
        missedMonth = Calendar.current.date(byAdding: .month, value: -1, to: month)
        missedDay = nil
        refillMissedPages()
    }

    @objc private func missedNextMonth() {
        let month = missedMonth ?? startOfMonth(Date())
        missedMonth = Calendar.current.date(byAdding: .month, value: 1, to: month)
        missedDay = nil
        refillMissedPages()
    }

    @objc private func missedDayClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue else { return }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        missedDay = f.date(from: raw)
        refillMissedPages()
    }

    private func refillMissedPages() {
        if current == .overview { fillOverview(lastStatus) }
        else if current == .schedule { fillSchedule() }
        else {
            fillOverview(lastStatus)
            fillSchedule()
        }
    }

    /// One missed class: the name, when it was, and a way to add a recording. Dropping a file on the row does the same.
    private func missedRow(_ slot: ClassSlot) -> NSView {
        let add = glassButton("Add recording…", symbol: "square.and.arrow.down", target: self, action: #selector(addMissedClicked(_:)))
        add.identifier = .init(slot.key)
        let row = formRow(slot.className.isEmpty ? slot.course : slot.className,
                          subtitle: "\(slot.label) · No recording",
                          icon: IconTile(slot.isEvent ? "star.fill" : "book.closed.fill", color: .systemOrange),
                          accessory: add)
        let drop = DropView()
        drop.onDrop = { [weak self] url in self?.onMissedFile(url, slot) }
        drop.translatesAutoresizingMaskIntoConstraints = false
        row.translatesAutoresizingMaskIntoConstraints = false
        drop.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: drop.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: drop.trailingAnchor),
            row.topAnchor.constraint(equalTo: drop.topAnchor),
            row.bottomAnchor.constraint(equalTo: drop.bottomAnchor),
        ])
        return drop
    }

    @objc private func addMissedClicked(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue,
              let slot = missedList.first(where: { $0.key == key }) else { return }
        onAddMissedRecording(slot)
    }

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
        if hasUpload() {
            card.add(formRow("Lecture schedule",
                             subtitle: "The week, corrections, and the start and end of classes.",
                             icon: IconTile("calendar.badge.clock", color: .systemRed),
                             accessory: glassButton("Show", target: self, action: #selector(showScheduleClicked))),
                     separatorInset: 48)
        }
        page.section("Schedule", card)

        if let missed = missedSection(footnote: "This month and last month. A recording still in the Inbox, or one that failed, still counts.") {
            page.section("Missed", missed.card, footnote: missed.footnote)
        }

        let classes = CardView()
        let names = classNames()
        if names.isEmpty {
            classes.add(formRow("No classes on the calendar yet",
                                subtitle: "Classes appear here when the calendar or an uploaded schedule has them.",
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
                                 glassButton("Paste schedule", symbol: "doc.on.clipboard", target: self, action: #selector(pasteClicked)),
                                 glassButton("Google Calendar…", symbol: "calendar.badge.plus", target: self, action: #selector(googleClicked))]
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

    /// Self-test: open or close the App icon card without a click.
    func setAppIconPickerOpen(_ open: Bool) {
        iconPicker.setOpen(open)
    }

    @objc private func uploadClicked() { onUpload() }
    @objc private func pasteClicked() { onPaste() }
    @objc private func calendarClicked() { onUseCalendar() }
    @objc private func googleClicked() { onGoogleCalendar() }
    @objc private func showScheduleClicked() { onShowSchedule() }
    @objc private func clearClicked() { onClear() }

    private func buildCanvasFields() {
        canvasURLField.placeholderString = "https://canvas.school.edu"
        canvasURLField.font = .systemFont(ofSize: 13)
        canvasURLField.translatesAutoresizingMaskIntoConstraints = false
        canvasURLField.widthAnchor.constraint(equalToConstant: 240).isActive = true
        canvasTokenField.placeholderString = "Access token"
        canvasTokenField.font = .systemFont(ofSize: 13)
        canvasTokenField.translatesAutoresizingMaskIntoConstraints = false
        canvasTokenField.widthAnchor.constraint(equalToConstant: 240).isActive = true
        if let saved = loadCanvasAccount() { canvasURLField.stringValue = saved.url }
        canvasURLDraft = canvasURLField.stringValue
    }

    private func rememberCanvasFields() {
        if !canvasURLField.stringValue.isEmpty { canvasURLDraft = canvasURLField.stringValue }
        if !canvasTokenField.stringValue.isEmpty { canvasTokenDraft = canvasTokenField.stringValue }
    }

    private func restoreCanvasFields() {
        if canvasURLField.stringValue.isEmpty { canvasURLField.stringValue = canvasURLDraft }
        if canvasTokenField.stringValue.isEmpty { canvasTokenField.stringValue = canvasTokenDraft }
    }

    private func canvasFailed(_ note: String) -> Bool {
        let n = note.lowercased()
        return n.contains("could not") || n.contains("rejected") || n.contains("paste")
            || n.contains("address") || n.contains("invalid") || n.contains("cannot")
            || n.contains("not found") || n.contains("connect canvas")
    }

    // MARK: integrations

    private func fillIntegrations() {
        // A 15 s refresh must not wipe a URL or token the user is still typing,
        // or a transfer choice (source, preview, skip) they are still making.
        if !canvasBusy, canvasURLField.currentEditor() != nil || canvasTokenField.currentEditor() != nil { return }
        let page = pages[.integrations]!
        page.clear()
        fillTransfer(page)
        fillCanvas(page)
    }

    private func buildTransferFields() {
        transferSourcePopup.removeAllItems()
        for source in transferSources {
            transferSourcePopup.addItem(withTitle: source.label)
            transferSourcePopup.lastItem?.representedObject = source.id
        }
        transferSourcePopup.target = self
        transferSourcePopup.action = #selector(transferSourceChanged)
    }

    private func fillTransfer(_ page: PageView) {
        transferSourcePopup.removeFromSuperview()
        if let idx = transferSources.firstIndex(where: { $0.id == transferSource }) {
            transferSourcePopup.selectItem(at: idx)
        }
        transferSourcePopup.isEnabled = !transferBusy
        let card = CardView()
        card.add(formRow("Source", subtitle: "Automatic reads the file names and the transcript. Override it if the guess is wrong.",
                         icon: IconTile("square.and.arrow.down.on.square", color: .systemTeal),
                         accessory: transferSourcePopup),
                 separatorInset: 48)
        let names = transferPaths.map(\.lastPathComponent).joined(separator: ", ")
        card.add(formRow("Export", subtitle: names.isEmpty ? "A folder, zip, or set of files from the other app." : names,
                         icon: IconTile("folder.fill", color: .systemTeal),
                         accessory: glassButton("Choose…", target: self, action: #selector(transferChooseClicked))),
                 separatorInset: 48)
        page.section("Transfer / Import", card, footnote: wrappingLabel(
            transferNote.isEmpty
                ? "Drop a folder or zip here, or choose the export. Lectern still transcribes the audio. The original text is kept beside our transcript."
                : transferNote,
            size: 12, color: transferNote.lowercased().contains("could not") || transferNote.lowercased().contains("missing")
                ? .systemOrange : .secondaryLabelColor))

        let drop = DropZone()
        drop.onDrop = { [weak self] url in self?.acceptTransferDrop(url) }
        let hint = wrappingLabel("Otter, Descript, Zoom, Teams, and the other apps. A plain recording can still go on Overview.",
                                 size: 12, color: .secondaryLabelColor)
        hint.alignment = .center
        let dropText = vstack([NSImageView(image: NSImage(systemSymbolName: "square.and.arrow.down",
                                                          accessibilityDescription: nil)!.withSymbolConfiguration(.init(pointSize: 22, weight: .light))!),
                               label("Drop an export here", weight: .medium), hint], spacing: 6, align: .centerX)
        dropText.translatesAutoresizingMaskIntoConstraints = false
        drop.addSubview(dropText)
        NSLayoutConstraint.activate([
            dropText.centerXAnchor.constraint(equalTo: drop.centerXAnchor),
            dropText.centerYAnchor.constraint(equalTo: drop.centerYAnchor),
            dropText.widthAnchor.constraint(lessThanOrEqualTo: drop.widthAnchor, constant: -40),
            drop.heightAnchor.constraint(equalToConstant: 120),
        ])
        page.add(drop, after: 12)
        drop.widthAnchor.constraint(equalTo: page.column.widthAnchor).isActive = true

        if let plan = transferPlan {
            let preview = CardView()
            let detected = plan.sourceLabel
            preview.add(formRow("Detected source", subtitle: transferSource == "auto" ? "Automatic" : "Overridden",
                                icon: IconTile("magnifyingglass", color: .systemTeal),
                                accessory: valueLabel(detected)),
                        separatorInset: 48)
            if plan.lectures.isEmpty {
                preview.add(formRow("No lectures recognised", subtitle: "Choose another folder, or pick the source by hand.",
                                    icon: IconTile("questionmark.folder", color: .systemGray)),
                            separatorInset: 48)
            }
            for (i, lec) in plan.lectures.enumerated() {
                var bits: [String] = []
                if !lec.date.isEmpty { bits.append(lec.date) }
                bits.append(lec.sourceLabel)
                if !lec.audio.isEmpty { bits.append(lec.audio) }
                if !lec.transcript.isEmpty { bits.append(lec.transcript) }
                if lec.textOnly { bits.append("no audio") }
                if lec.skip { bits.append("skipped") }
                let skip = glassButton(lec.skip ? "Include" : "Skip", target: self, action: #selector(transferSkipClicked(_:)))
                skip.identifier = NSUserInterfaceItemIdentifier(String(i))
                skip.isEnabled = !transferBusy
                var accessory: NSView = skip
                let choices = plan.unmatched.filter { $0.kind == "transcript" }
                if !choices.isEmpty {
                    let pair = NSPopUpButton()
                    pair.addItem(withTitle: lec.transcript.isEmpty ? "Pair transcript…" : lec.transcript)
                    for item in choices { pair.addItem(withTitle: item.name) }
                    pair.identifier = NSUserInterfaceItemIdentifier(String(i))
                    pair.target = self
                    pair.action = #selector(transferPairClicked(_:))
                    pair.isEnabled = !transferBusy
                    accessory = hstack([pair, skip], spacing: 8)
                }
                preview.add(formRow(lec.title, subtitle: bits.joined(separator: " · "),
                                    icon: IconTile(lec.textOnly ? "doc.text" : "waveform", color: lec.skip ? .systemGray : .systemTeal),
                                    accessory: accessory),
                            separatorInset: 48)
            }
            for item in plan.unmatched {
                preview.add(formRow(item.name, subtitle: "Unmatched \(item.kind)",
                                    icon: IconTile("exclamationmark.triangle", color: .systemOrange)),
                            separatorInset: 48)
            }
            let importBtn = glassButton(transferBusy ? "Importing…" : "Import", role: .primary,
                                        target: self, action: #selector(transferImportClicked))
            importBtn.isEnabled = !transferBusy && plan.lectures.contains(where: { !$0.skip })
            preview.add(formRow("Import", subtitle: "Copies into the Inbox and starts the usual transcription.",
                                accessory: importBtn), separatorInset: 48)
            page.section("Preview", preview, footnote: wrappingLabel(
                transferReport.isEmpty ? "Skip a row to leave it out. Lectern does not rewrite the export folder." : transferReport,
                size: 12, color: .secondaryLabelColor))
        } else if !transferReport.isEmpty {
            page.section(nil, CardView(), footnote: wrappingLabel(transferReport, size: 12, color: .secondaryLabelColor))
        }
    }

    func acceptTransferDrop(_ url: URL) {
        if !transferPaths.contains(url) { transferPaths.append(url) }
        transferReport = ""
        refreshTransferPreview()
    }

    func loadTransferPreview(paths: [URL], source: String) {
        transferPaths = paths
        transferSource = source
        refreshTransferPreview()
    }

    /// Self-test: preview on this thread so the dump sees the recognised lectures.
    func loadTransferPreviewNow(paths: [URL], source: String) {
        transferPaths = paths
        transferSource = source
        let (plan, error) = previewTransfer(paths: paths, source: source, pairings: nil)
        if let plan {
            transferPlan = plan
            transferNote = plan.lectures.isEmpty
                ? "Nothing recognised in that export."
                : "\(plan.lectures.count) lecture\(plan.lectures.count == 1 ? "" : "s") recognised."
        } else {
            transferNote = error.isEmpty ? "The export could not be read." : error
        }
        fillIntegrations()
    }

    private func transferPairingsFile() -> URL {
        meetingsDir.appendingPathComponent("transfer-pairings.json")
    }

    private func refreshTransferPreview() {
        guard !transferPaths.isEmpty else {
            transferPlan = nil
            fillIntegrations()
            return
        }
        transferBusy = true
        transferNote = "Reading the export…"
        fillIntegrations()
        let paths = transferPaths
        let source = transferSource
        DispatchQueue.global(qos: .userInitiated).async {
            let (plan, error) = previewTransfer(paths: paths, source: source, pairings: nil)
            DispatchQueue.main.async {
                self.transferBusy = false
                if let plan {
                    var next = plan
                    if let old = self.transferPlan {
                        let skipped = Set(old.lectures.filter(\.skip).map(\.id))
                        var paired: [String: TransferLecture] = [:]
                        for lec in old.lectures { paired[lec.id] = lec }
                        for i in next.lectures.indices {
                            if skipped.contains(next.lectures[i].id) { next.lectures[i].skip = true }
                            if let prev = paired[next.lectures[i].id], !prev.transcriptPath.isEmpty,
                               prev.transcriptPath != next.lectures[i].transcriptPath {
                                next.lectures[i].transcript = prev.transcript
                                next.lectures[i].transcriptPath = prev.transcriptPath
                                next.lectures[i].textOnly = next.lectures[i].audioPath.isEmpty
                            }
                        }
                    }
                    self.transferPlan = next
                    self.transferNote = next.lectures.isEmpty
                        ? "Nothing recognised in that export."
                        : "\(next.lectures.count) lecture\(next.lectures.count == 1 ? "" : "s") recognised."
                } else {
                    self.transferNote = error.isEmpty ? "The export could not be read." : error
                }
                self.fillIntegrations()
            }
        }
    }

    @objc private func transferSourceChanged() {
        let idx = transferSourcePopup.indexOfSelectedItem
        if idx >= 0, idx < transferSources.count { transferSource = transferSources[idx].id }
        if !transferPaths.isEmpty { refreshTransferPreview() }
        else { fillIntegrations() }
    }

    @objc private func transferChooseClicked() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Choose"
        panel.message = "Choose a folder, zip, or files exported from the other app."
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        transferPaths = panel.urls
        transferReport = ""
        refreshTransferPreview()
    }

    @objc private func transferPairClicked(_ sender: NSPopUpButton) {
        guard var plan = transferPlan, let raw = sender.identifier?.rawValue, let i = Int(raw),
              plan.lectures.indices.contains(i) else { return }
        let title = sender.titleOfSelectedItem ?? ""
        if title == "Pair transcript…" || title == plan.lectures[i].transcript { return }
        if let item = plan.unmatched.first(where: { $0.name == title }) {
            plan.lectures[i].transcript = item.name
            plan.lectures[i].transcriptPath = item.path
            plan.lectures[i].textOnly = plan.lectures[i].audioPath.isEmpty
            plan.lectures[i].audioOnly = false
            plan.unmatched.removeAll { $0.path == item.path }
            transferPlan = plan
            fillIntegrations()
        }
    }

    @objc private func transferSkipClicked(_ sender: NSButton) {
        guard var plan = transferPlan, let raw = sender.identifier?.rawValue, let i = Int(raw),
              plan.lectures.indices.contains(i) else { return }
        plan.lectures[i].skip.toggle()
        transferPlan = plan
        fillIntegrations()
    }

    @objc private func transferImportClicked() {
        guard let plan = transferPlan, !transferPaths.isEmpty else { return }
        writeTransferPairings(plan.lectures, to: transferPairingsFile())
        transferBusy = true
        transferNote = "Importing…"
        fillIntegrations()
        let paths = transferPaths
        let source = transferSource
        let pairings = transferPairingsFile()
        DispatchQueue.global(qos: .userInitiated).async {
            let (report, error) = importTransfer(paths: paths, source: source, pairings: pairings)
            DispatchQueue.main.async {
                self.transferBusy = false
                if error.isEmpty {
                    self.transferReport = report
                    self.transferNote = "Import finished."
                    kickDraftAgent()
                } else {
                    self.transferNote = error
                }
                self.fillIntegrations()
                self.noteChange()
            }
        }
    }

    /// Canvas actions change Integrations, and class names on Schedule.
    private func fillCanvasPages() {
        fillIntegrations()
        fillSchedule()
    }

    /// Disclosure header for the Canvas class list on Integrations.
    private func canvasClassListHeader() -> NSView {
        let b = NSButton(title: "Classes", target: self, action: #selector(toggleCanvasClassList))
        b.isBordered = false
        b.bezelStyle = .inline
        b.image = NSImage(systemSymbolName: canvasClassListOpen ? "chevron.down" : "chevron.right",
                          accessibilityDescription: canvasClassListOpen ? "Collapse Canvas classes" : "Expand Canvas classes")
        b.imagePosition = .imageLeading
        b.font = .systemFont(ofSize: 13, weight: .semibold)
        b.alignment = .left
        let pad = hstack([b], spacing: 0)
        pad.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 0)
        return pad
    }

    @objc private func toggleCanvasClassList() {
        canvasClassListOpen.toggle()
        fillIntegrations()
    }

    /// Self-test: open or close the Canvas class list without a click.
    func setCanvasClassListOpen(_ open: Bool) {
        canvasClassListOpen = open
        fillIntegrations()
    }

    private func fillCanvas(_ page: PageView) {
        rememberCanvasFields()
        canvasURLField.removeFromSuperview()
        canvasTokenField.removeFromSuperview()
        let card = CardView()
        if canvasConnected(), let account = loadCanvasAccount() {
            let who = account.user.isEmpty ? account.url : "\(account.user) · \(account.url)"
            card.add(formRow("Canvas", subtitle: who,
                             icon: IconTile("building.columns.fill", color: .systemOrange),
                             accessory: valueLabel(canvasBusy ? "Working…" : "\(account.courses.count) classes")),
                     separatorInset: 48)
            if !account.courses.isEmpty {
                card.add(canvasClassListHeader(), separatorInset: 48)
            }
            if canvasClassListOpen {
                for course in account.courses {
                    let detail = [course.code, course.name].filter { !$0.isEmpty && $0 != course.className }.joined(separator: " · ")
                    let remove = glassButton("Remove", role: .destructive, target: self, action: #selector(canvasRemoveClicked(_:)))
                    remove.identifier = NSUserInterfaceItemIdentifier(String(course.id))
                    remove.isEnabled = !canvasBusy
                    card.add(formRow(course.className, subtitle: detail.isEmpty ? "Remove this if it is not a class." : detail,
                                     icon: IconTile("book.closed.fill", color: .systemOrange),
                                     accessory: remove, truncatesTitle: true),
                             separatorInset: 48)
                }
            }
            if account.courses.isEmpty {
                card.add(formRow("No classes yet", subtitle: "Check classes reads the courses this token can see.",
                                 icon: IconTile("book.closed.fill", color: .systemGray)), separatorInset: 48)
            }
            let files = canvasSavedFileCount()
            let folder = shortHomePath(meetingsDir.appendingPathComponent("Canvas"))
            card.add(formRow("Files", subtitle: canvasBusy && canvasNote.contains("Pulling") ? canvasNote : folder,
                             icon: IconTile("folder.fill", color: .systemOrange),
                             accessory: valueLabel(canvasBusy && canvasNote.contains("Pulling") ? "Pulling…" : (files == 0 ? "None yet" : "\(files) saved"))),
                     separatorInset: 48)
            let check = glassButton("Check classes", target: self, action: #selector(canvasCheckClicked))
            let words = glassButton("Make word lists", role: .primary, target: self, action: #selector(canvasWordsClicked))
            let disconnect = glassButton("Disconnect", role: .destructive, target: self, action: #selector(canvasDisconnectClicked))
            check.isEnabled = !canvasBusy
            words.isEnabled = !canvasBusy
            disconnect.isEnabled = !canvasBusy
            card.add(formRow("Documents", subtitle: "Each class gets the words that only its Canvas files use. The files stay in Meetings/Canvas.",
                             accessory: hstack([check, words, disconnect], spacing: 8)), separatorInset: 48)
        } else {
            restoreCanvasFields()
            card.add(formRow("Canvas URL", subtitle: "The school's Canvas site.",
                             icon: IconTile("link", color: .systemOrange), accessory: canvasURLField),
                     separatorInset: 48)
            card.add(formRow("Access token", subtitle: "In Canvas: Account → Settings → New Access Token.",
                             icon: IconTile("key.fill", color: .systemOrange), accessory: canvasTokenField),
                     separatorInset: 48)
            let connect = glassButton(canvasBusy ? "Connecting…" : "Connect", role: .primary,
                                      target: self, action: #selector(canvasConnectClicked))
            connect.isEnabled = !canvasBusy
            canvasURLField.isEnabled = !canvasBusy
            canvasTokenField.isEnabled = !canvasBusy
            let connectHelp = canvasBusy
                ? (canvasNote.isEmpty ? "Checking Canvas…" : canvasNote)
                : "Connect lists the classes this token can see."
            card.add(formRow("Connect", subtitle: connectHelp,
                             icon: IconTile("arrow.right.circle.fill", color: .systemOrange),
                             accessory: connect), separatorInset: 48)
        }
        let note = canvasNote.isEmpty
            ? "The token stays in Lectern's folder. Course files are saved in Meetings/Canvas."
            : canvasNote
        page.section("Canvas", card, footnote: wrappingLabel(note, size: 12, color: canvasFailed(canvasNote) ? .systemOrange : .secondaryLabelColor))
    }

    private func canvasProgress(_ text: String) {
        DispatchQueue.main.async {
            self.canvasNote = text
            self.fillCanvasPages()
        }
    }

    @objc private func canvasConnectClicked() {
        rememberCanvasFields()
        window.makeFirstResponder(nil)
        let url = canvasURLDraft.isEmpty ? canvasURLField.stringValue : canvasURLDraft
        let token = canvasTokenDraft.isEmpty ? canvasTokenField.stringValue : canvasTokenDraft
        if canvasOrigin(url) == nil {
            canvasNote = "A Canvas address looks like https://canvas.school.edu."
            fillCanvasPages()
            return
        }
        if canvasCleanToken(token).isEmpty {
            canvasNote = "Paste the access token from Canvas."
            fillCanvasPages()
            return
        }
        canvasBusy = true
        canvasNote = "Checking Canvas…"
        fillCanvasPages()
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let account = try connectCanvas(url: url, token: token)
                DispatchQueue.main.async {
                    self.canvasBusy = false
                    self.canvasTokenDraft = ""
                    self.canvasTokenField.stringValue = ""
                    self.canvasURLDraft = account.url
                    self.canvasURLField.stringValue = account.url
                    self.canvasNote = account.courses.isEmpty
                        ? "Connected. This token sees no classes."
                        : "Connected. \(account.courses.count) classes."
                    self.fillCanvasPages()
                }
            } catch {
                DispatchQueue.main.async {
                    self.canvasBusy = false
                    self.canvasNote = error.localizedDescription
                    self.restoreCanvasFields()
                    self.fillCanvasPages()
                }
            }
        }
    }

    @objc private func canvasCheckClicked() {
        canvasBusy = true
        canvasNote = "Checking classes…"
        fillCanvasPages()
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let account = try refreshCanvasCourses()
                DispatchQueue.main.async {
                    self.canvasBusy = false
                    self.canvasNote = account.courses.isEmpty ? "This token sees no classes." : "\(account.courses.count) classes."
                    self.fillCanvasPages()
                }
            } catch {
                DispatchQueue.main.async {
                    self.canvasBusy = false
                    self.canvasNote = error.localizedDescription
                    self.fillCanvasPages()
                }
            }
        }
    }

    @objc private func canvasWordsClicked() {
        canvasBusy = true
        canvasNote = "Pulling documents from Canvas…"
        fillCanvasPages()
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let notes = try buildCanvasWordLists { text in self.canvasProgress(text) }
                DispatchQueue.main.async {
                    self.canvasBusy = false
                    let files = canvasSavedFileCount()
                    self.canvasNote = notes.joined(separator: " ") + " \(files) documents in Meetings/Canvas."
                    self.fillCanvasPages()
                    self.fillDictionary()
                }
            } catch {
                DispatchQueue.main.async {
                    self.canvasBusy = false
                    self.canvasNote = error.localizedDescription
                    self.fillCanvasPages()
                }
            }
        }
    }

    @objc private func canvasRemoveClicked(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue, let id = Int(raw),
              let course = loadCanvasAccount()?.courses.first(where: { $0.id == id }) else { return }
        let alert = NSAlert()
        alert.messageText = "Remove \(course.className)?"
        alert.informativeText = "Lectern will stop treating this Canvas course as a class. Check classes will not bring it back. Its Canvas files and word list are deleted. Transcripts stay."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        if #available(macOS 11, *) { alert.buttons.first?.hasDestructiveAction = true }
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let account = removeCanvasCourse(id: id)
        let n = account?.courses.count ?? 0
        canvasNote = n == 0 ? "Removed \(course.className). This token sees no classes." : "Removed \(course.className)."
        fillCanvasPages()
        fillDictionary()
    }

    @objc private func canvasDisconnectClicked() {
        let alert = NSAlert()
        alert.messageText = "Disconnect Canvas?"
        alert.informativeText = "The token is forgotten. Word lists already written stay."
        alert.addButton(withTitle: "Disconnect")
        alert.addButton(withTitle: "Cancel")
        if #available(macOS 11, *) { alert.buttons.first?.hasDestructiveAction = true }
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        clearCanvas()
        canvasTokenDraft = ""
        canvasTokenField.stringValue = ""
        canvasNote = "Canvas disconnected."
        fillCanvasPages()
    }

    // MARK: dictionary

    private func dictionaryTermTitle(_ term: DictionaryTerm) -> String {
        term.aliases.isEmpty ? term.term : "\(term.term): \(term.aliases.joined(separator: ", "))"
    }

    private func dictionaryTermBlock(_ terms: [DictionaryTerm]) -> NSView {
        let groups: [(DictionarySource, [DictionaryTerm])] = [
            (.syllabus, terms.filter { $0.source == .syllabus }),
            (.canvas, terms.filter { $0.source == .canvas }),
            (.hand, terms.filter { $0.source == .hand }),
        ]
        let holder = NSView()
        holder.translatesAutoresizingMaskIntoConstraints = false
        var previous: NSView?
        for (source, items) in groups where !items.isEmpty {
            let heading = label(source.rawValue, size: 11, weight: .semibold, color: .secondaryLabelColor)
            heading.translatesAutoresizingMaskIntoConstraints = false
            let flow = FlowView()
            for term in items { flow.add(TermChip(dictionaryTermTitle(term))) }
            holder.addSubview(heading)
            holder.addSubview(flow)
            NSLayoutConstraint.activate([
                heading.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
                heading.trailingAnchor.constraint(lessThanOrEqualTo: holder.trailingAnchor),
                flow.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
                flow.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
                heading.topAnchor.constraint(equalTo: previous?.bottomAnchor ?? holder.topAnchor, constant: previous == nil ? 0 : 10),
                flow.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 6),
            ])
            previous = flow
        }
        previous?.bottomAnchor.constraint(equalTo: holder.bottomAnchor).isActive = true
        return holder
    }

    private func fillDictionary() {
        let page = pages[.dictionary]!
        page.clear()
        let intro = wrappingLabel("Each class has its own dictionary of keywords and jargon. Refresh gathers terms from that class's documents. Open the word list to edit it by hand.",
                                  size: 12, color: .secondaryLabelColor)
        let introPad = hstack([intro], spacing: 0)
        introPad.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        intro.translatesAutoresizingMaskIntoConstraints = false
        intro.widthAnchor.constraint(equalTo: introPad.widthAnchor, constant: -8).isActive = true
        page.add(introPad, after: 16)

        let extras = classNames()
        let dicts = loadClassDictionaries(extra: extras)
        if dicts.isEmpty {
            let empty = CardView()
            empty.add(formRow("Add a class to start a dictionary",
                              subtitle: "Connect Canvas on Integrations, or add a class on Schedule. Each class gets a word list you can refresh or edit.",
                              icon: IconTile("character.book.closed", color: .systemIndigo)),
                      separatorInset: 48)
            page.section(nil, empty)
        } else {
            for dict in dicts {
                let card = CardView()
                let count = dict.terms.isEmpty ? "No terms yet" : (dict.terms.count == 1 ? "1 term" : "\(dict.terms.count) terms")
                card.add(formRow(dict.name, subtitle: dict.about.isEmpty ? dict.documentNote : "\(dict.about) · \(dict.documentNote)",
                                 icon: IconTile("character.book.closed.fill", color: .systemIndigo),
                                 accessory: valueLabel(count)),
                         separatorInset: 48)
                let refresh = glassButton(dictionaryBusy ? "Reading…" : "Refresh from documents",
                                          target: self, action: #selector(dictionaryRefreshClicked(_:)))
                refresh.identifier = .init(dict.name)
                refresh.isEnabled = !dictionaryBusy
                let open = glassButton("Open word list", target: self, action: #selector(dictionaryOpenClicked(_:)))
                open.identifier = .init(dict.name)
                open.isEnabled = dict.hasFile && !dictionaryBusy
                card.add(formRow("Word list", subtitle: shortHomePath(dict.file),
                                 accessory: hstack([refresh, open], spacing: 8)),
                         separatorInset: 48)
                if dict.terms.isEmpty {
                    card.add(formRow("No terms gathered yet",
                                     subtitle: "Refresh reads this class's Canvas documents or syllabus.",
                                     icon: IconTile("text.book.closed", color: .systemGray)),
                             separatorInset: 48)
                } else {
                    card.add(dictionaryTermBlock(dict.terms), separatorInset: 14, vertical: 10, minHeight: 36)
                }
                page.section(dict.name, card)
            }
        }
        if !dictionaryNote.isEmpty {
            let note = wrappingLabel(dictionaryNote, size: 12,
                                     color: dictionaryNote.hasPrefix("Could not") || dictionaryNote.contains("no documents") ? .systemOrange : .secondaryLabelColor)
            let pad = hstack([note], spacing: 0)
            pad.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
            note.translatesAutoresizingMaskIntoConstraints = false
            note.widthAnchor.constraint(equalTo: pad.widthAnchor, constant: -8).isActive = true
            page.add(pad, after: 12)
        }
    }

    @objc private func dictionaryRefreshClicked(_ sender: NSButton) {
        let name = sender.identifier?.rawValue ?? ""
        guard !name.isEmpty else { return }
        dictionaryBusy = true
        dictionaryNote = "Reading \(name) documents…"
        fillDictionary()
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let note = try refreshClassDictionary(name)
                DispatchQueue.main.async {
                    self.dictionaryBusy = false
                    self.dictionaryNote = note
                    self.fillDictionary()
                }
            } catch {
                DispatchQueue.main.async {
                    self.dictionaryBusy = false
                    self.dictionaryNote = error.localizedDescription
                    self.fillDictionary()
                }
            }
        }
    }

    @objc private func dictionaryOpenClicked(_ sender: NSButton) {
        let name = sender.identifier?.rawValue ?? ""
        guard !name.isEmpty else { return }
        let file = classVocabURL(name)
        if FileManager.default.fileExists(atPath: file.path) {
            NSWorkspace.shared.open(file)
        } else {
            onReveal(vocabDir)
        }
    }

    // MARK: models

    private func buildModels() {
        let page = pages[.models]!
        guard catalog != nil else {
            modelNote.stringValue = "Model list missing (\(modelCatalogURL().path))."
            page.add(modelNote)
            page.section("Cloud clients", cloudAssignCard)
            page.section(nil, cloudClientsCard, footnote: cloudNote)
            page.section("Naming scheme", schemeCard, footnote: schemeNote)
            page.section("Lecture naming", namerCard, footnote: namerNote)
            page.section("On this Mac", downloadsCard, footnote: downloadsNote)
            refreshCloudClients()
            refreshScheme()
            refreshNamer()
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
        page.section("Cloud clients", cloudAssignCard)
        page.section(nil, cloudClientsCard, footnote: cloudNote)
        page.section("Naming scheme", schemeCard, footnote: schemeNote)
        page.section("Lecture naming", namerCard, footnote: namerNote)
        page.section("On this Mac", downloadsCard, footnote: downloadsNote)
        schemePopup.target = self
        schemePopup.action = #selector(pickNamingPreset)
        if #available(macOS 26, *) {
            schemePopup.bezelStyle = .glass; schemePopup.borderShape = .capsule
        }
        cloudDraftPopup.target = self
        cloudDraftPopup.action = #selector(pickCloudDraft)
        cloudAccuratePopup.target = self
        cloudAccuratePopup.action = #selector(pickCloudAccurate)
        if #available(macOS 26, *) {
            cloudDraftPopup.bezelStyle = .glass; cloudDraftPopup.borderShape = .capsule
            cloudAccuratePopup.bezelStyle = .glass; cloudAccuratePopup.borderShape = .capsule
        }
        refreshCloudClients()
        buildMarketRows()
    }

    private func marketButton(title: String, id: String, action: Selector, primary: Bool) -> NSButton {
        let b = glassButton(title, role: primary ? .primary : .normal, size: .small, target: self, action: action)
        b.identifier = NSUserInterfaceItemIdentifier(id)
        return b
    }

    /// One draft or accurate marketplace row. The title, icons, Use button, and In use label stay; a later refresh only changes which of those are showing.
    private final class MarketRow {
        let id: String
        let stack: NSStackView
        let status: NSTextField
        let plainIcon: IconTile
        let starIcon: IconTile?
        let inUseLabel: NSTextField
        let useButton: NSButton

        init(id: String, stack: NSStackView, status: NSTextField, plainIcon: IconTile, starIcon: IconTile?,
             inUseLabel: NSTextField, useButton: NSButton) {
            self.id = id
            self.stack = stack
            self.status = status
            self.plainIcon = plainIcon
            self.starIcon = starIcon
            self.inUseLabel = inUseLabel
            self.useButton = useButton
        }
    }

    /// Ids and names, so a catalog edit rebuilds the rows and a choice change does not.
    private func marketCatalogKey(_ options: [ModelOption]) -> [String] {
        options.map { "\($0.id)\t\($0.name)" }
    }

    private func marketPlainIcon(accurate: Bool, off: Bool) -> IconTile {
        if accurate && off { return IconTile("pause.circle.fill", color: .systemGray) }
        return accurate ? IconTile("sparkles", color: .systemPurple) : IconTile("hare.fill", color: .systemTeal)
    }

    private func setMarketUsePrimary(_ button: NSButton, primary: Bool) {
        if #available(macOS 26, *) {
            button.tintProminence = primary ? .primary : .automatic
        } else {
            button.bezelColor = primary ? .controlAccentColor : nil
        }
    }

    private func applyMarketRowState(_ row: MarketRow, accurate: Bool, option: ModelOption, inUse: Bool, recommended: Bool) {
        let line = modelMarketSubtitle(option, accurate: accurate, recommended: recommended)
        if row.status.stringValue != line { row.status.stringValue = line }
        if let star = row.starIcon {
            let showStar = recommended && option.id != "off"
            star.isHidden = !showStar
            row.plainIcon.isHidden = showStar
        }
        row.inUseLabel.isHidden = !inUse
        row.useButton.isHidden = inUse
        setMarketUsePrimary(row.useButton, primary: recommended)
    }

    private func buildMarketRow(_ option: ModelOption, accurate: Bool, inUse: Bool, recommended: Bool) -> MarketRow {
        let off = option.id == "off"
        let plainIcon = marketPlainIcon(accurate: accurate, off: off)
        let starIcon = off ? nil : IconTile("star.fill", color: .systemBlue)
        let buttonID = accurate ? "accurate:\(option.id)" : "fast:\(option.id)"
        let inUseLabel = valueLabel("In use")
        let useButton = marketButton(title: "Use", id: buttonID, action: #selector(useMarketModel(_:)), primary: recommended)
        let accessory = hstack([inUseLabel, useButton], spacing: 0)
        let title = accurate && off ? "Off, keep the draft" : option.name
        let stack = formRow(title, subtitle: modelMarketSubtitle(option, accurate: accurate, recommended: recommended),
                            icon: plainIcon, accessory: accessory) as! NSStackView
        let status = (stack.arrangedSubviews[1] as! NSStackView).arrangedSubviews[1] as! NSTextField
        if let starIcon {
            stack.insertArrangedSubview(starIcon, at: 1)
        }
        let row = MarketRow(id: option.id, stack: stack, status: status, plainIcon: plainIcon, starIcon: starIcon,
                            inUseLabel: inUseLabel, useButton: useButton)
        applyMarketRowState(row, accurate: accurate, option: option, inUse: inUse, recommended: recommended)
        return row
    }

    /// Build the draft or accurate rows once. Later refreshes update In use, Use, recommended, and the short status line.
    private func syncMarketList(_ card: CardView, rows: inout [MarketRow], key: inout [String], options: [ModelOption],
                                accurate: Bool, inUseId: String, cloudOn: Bool, recommendedId: String) {
        let next = marketCatalogKey(options)
        if key != next || rows.count != options.count {
            card.removeAllRows()
            rows = options.map { option in
                let row = buildMarketRow(option, accurate: accurate,
                                         inUse: option.id == inUseId && !cloudOn,
                                         recommended: option.id == recommendedId)
                card.add(row.stack, separatorInset: 48)
                return row
            }
            key = next
            return
        }
        for (row, option) in zip(rows, options) {
            applyMarketRowState(row, accurate: accurate, option: option,
                                inUse: option.id == inUseId && !cloudOn,
                                recommended: option.id == recommendedId)
        }
    }

    /// Put the marketplace rows on the Models page when the window is created. Later refreshes reuse them.
    private func buildMarketRows() {
        guard let catalog else { return }
        let ids = currentModelIds()
        let rec = recommendedPair(catalog)
        let cloud = loadCloudStore()
        syncMarketList(draftMarket, rows: &draftMarketRows, key: &draftMarketKey, options: catalog.fast,
                       accurate: false, inUseId: ids.fast, cloudOn: cloud.draft != nil, recommendedId: rec.fast)
        syncMarketList(accurateMarket, rows: &accurateMarketRows, key: &accurateMarketKey, options: catalog.accurate,
                       accurate: true, inUseId: ids.accurate, cloudOn: cloud.accurate != nil, recommendedId: rec.accurate)
    }

    private func refreshMarket() {
        guard let catalog else { return }
        let ids = currentModelIds()
        let rec = recommendedPair(catalog)
        let host = accurateHost()
        var spec = "\(machineChip()), \(machineMemoryGB()) GB, macOS \(machineMacOSMajor())."
        if !host.isEmpty { spec += " Accurate pass on \(host)." }
        let cloud = loadCloudStore()
        if let draft = cloudClient(id: cloud.draft) { spec += " Draft on \(draft.name)." }
        if let accurate = cloudClient(id: cloud.accurate) { spec += " Accurate pass on \(accurate.name)." }
        specNote.stringValue = spec

        recommendCard.removeAllRows()
        let fastName = catalog.fast.first { $0.id == rec.fast }?.name ?? rec.fast
        let accName = catalog.accurate.first { $0.id == rec.accurate }?.name ?? rec.accurate
        let usingRec = ids.fast == rec.fast && ids.accurate == rec.accurate && cloud.draft == nil && cloud.accurate == nil
        let accurateWhere: String = {
            if let client = cloudClient(id: cloud.accurate) { return "On \(client.name)." }
            return host.isEmpty ? "Overnight on this Mac." : "On the GPU host."
        }()
        recommendCard.add(formRow("Draft", subtitle: cloudClient(id: cloud.draft) == nil ? "Minutes after a recording lands." : "Sent to the cloud client.",
                                  icon: IconTile("hare.fill", color: .systemTeal),
                                  accessory: valueLabel(cloudClient(id: cloud.draft)?.name ?? fastName)), separatorInset: 48)
        recommendCard.add(formRow("Accurate pass", subtitle: accurateWhere,
                                  icon: IconTile("sparkles", color: .systemPurple),
                                  accessory: valueLabel(cloudClient(id: cloud.accurate)?.name ?? accName)), separatorInset: 48)
        recommendCard.add(formRow(usingRec ? "Using the recommended pair" : "Recommended pair",
                                  subtitle: rec.reason,
                                  icon: IconTile("checkmark.seal.fill", color: .systemBlue),
                                  accessory: usingRec ? valueLabel("In use") : marketButton(title: "Use recommended", id: rec.level, action: #selector(useRecommended), primary: true)),
                          separatorInset: 48)

        syncMarketList(draftMarket, rows: &draftMarketRows, key: &draftMarketKey, options: catalog.fast,
                       accurate: false, inUseId: ids.fast, cloudOn: cloud.draft != nil, recommendedId: rec.fast)
        syncMarketList(accurateMarket, rows: &accurateMarketRows, key: &accurateMarketKey, options: catalog.accurate,
                       accurate: true, inUseId: ids.accurate, cloudOn: cloud.accurate != nil, recommendedId: rec.accurate)
        modelNote.stringValue = "Pick a draft for the fast pass and a model for the accurate pass. Lectern downloads the models you pick. Next run uses them. Transcripts already finished are left alone."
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
        assignCloudClient(role: "draft", id: nil)
        assignCloudClient(role: "accurate", id: nil)
        (NSApp.delegate as? App)?.downloadChosenModels(includeAccurate: true)
        syncSettings()
    }

    @objc private func useMarketModel(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue else { return }
        let ids = currentModelIds()
        var fast = ids.fast, accurate = ids.accurate
        if raw.hasPrefix("fast:") {
            fast = String(raw.dropFirst(5))
            assignCloudClient(role: "draft", id: nil)
        }
        if raw.hasPrefix("accurate:") {
            accurate = String(raw.dropFirst(9))
            assignCloudClient(role: "accurate", id: nil)
        }
        let keep = catalog?.levels.first { $0.fast == fast && $0.accurate == accurate }?.id
        writeModelChoice(fast: fast, accurate: accurate, level: keep)
        (NSApp.delegate as? App)?.downloadChosenModels(includeAccurate: true)
        syncSettings()
    }

    private func fillCloudPopup(_ popup: NSPopUpButton, selected: String?) {
        popup.removeAllItems()
        popup.addItem(withTitle: "On this Mac")
        popup.lastItem?.representedObject = ""
        for client in loadCloudStore().clients {
            popup.addItem(withTitle: client.ready ? client.name : "\(client.name) (\(client.readyLabel))")
            popup.lastItem?.representedObject = client.id
        }
        if let selected, let i = popup.itemArray.firstIndex(where: { ($0.representedObject as? String) == selected }) {
            popup.selectItem(at: i)
        } else {
            popup.selectItem(at: 0)
        }
    }

    private func refreshCloudClients() {
        let store = loadCloudStore()
        cloudAssignCard.removeAllRows()
        fillCloudPopup(cloudDraftPopup, selected: store.draft)
        fillCloudPopup(cloudAccuratePopup, selected: store.accurate)
        cloudAssignCard.add(formRow("Draft", subtitle: "The fast pass, minutes after a recording lands. On this Mac keeps the local model.",
                                    icon: IconTile("hare.fill", color: .systemTeal),
                                    accessory: cloudDraftPopup), separatorInset: 48)
        cloudAssignCard.add(formRow("Accurate pass", subtitle: "The second pass. A cloud client runs whenever a draft is waiting.",
                                    icon: IconTile("sparkles", color: .systemPurple),
                                    accessory: cloudAccuratePopup), separatorInset: 48)

        cloudClientsCard.removeAllRows()
        if store.clients.isEmpty {
            cloudClientsCard.add(formRow("No cloud clients yet",
                                         subtitle: "Pick a provider, then paste its key. Lectern fills in the usual model.",
                                         icon: IconTile("cloud", color: .systemBlue),
                                         accessory: glassButton("Add a cloud client", target: self, action: #selector(addCloudClient))),
                                  separatorInset: 48)
        } else {
            for client in store.clients {
                var uses: [String] = []
                if store.draft == client.id { uses.append("Draft") }
                if store.accurate == client.id { uses.append("Accurate pass") }
                let key = cloudHasKey(client.id) ? client.readyLabel : "No API key"
                let used = uses.isEmpty ? "Not assigned" : uses.joined(separator: " and ")
                let edit = glassButton("Edit", size: .small, target: self, action: #selector(editCloudClientRow(_:)))
                edit.identifier = NSUserInterfaceItemIdentifier(client.id)
                let remove = glassButton("Remove", role: .destructive, size: .small, target: self, action: #selector(removeCloudClientRow(_:)))
                remove.identifier = NSUserInterfaceItemIdentifier(client.id)
                cloudClientsCard.add(formRow(client.name, subtitle: "\(client.model) · \(used) · \(key)",
                                             icon: IconTile("cloud.fill", color: .systemBlue),
                                             accessory: hstack([edit, remove], spacing: 8)),
                                      separatorInset: 48)
            }
            cloudClientsCard.add(formRow("Add a cloud client", subtitle: "Another provider, or a second key for the same one.",
                                         icon: IconTile("plus.circle.fill", color: .systemBlue),
                                         accessory: glassButton("Add a cloud client", target: self, action: #selector(addCloudClient))),
                                  separatorInset: 48)
        }
        cloudNote.stringValue = "Audio for an assigned pass goes to that client. Speaker labels stay on this Mac. Keys stay in Lectern's folder. Check your school's rules before sending a lecture off this Mac."
    }

    @objc private func pickCloudDraft() {
        let id = cloudDraftPopup.selectedItem?.representedObject as? String
        assignCloudClient(role: "draft", id: (id?.isEmpty == false) ? id : nil)
        syncSettings()
    }

    @objc private func pickCloudAccurate() {
        let id = cloudAccuratePopup.selectedItem?.representedObject as? String
        assignCloudClient(role: "accurate", id: (id?.isEmpty == false) ? id : nil)
        syncSettings()
    }

    @objc private func addCloudClient() {
        _ = editCloudClient(nil)
        syncSettings()
    }

    @objc private func editCloudClientRow(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let client = cloudClient(id: id) else { return }
        _ = editCloudClient(client)
        syncSettings()
    }

    @objc private func removeCloudClientRow(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let client = cloudClient(id: id) else { return }
        guard confirmRemove("Remove \(client.name)?", "The key is deleted too. A pass assigned to this client goes back to this Mac.") else { return }
        removeCloudClient(id)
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
        hotkeyButton.onBegin = { [weak self] in self?.onHotKeyPause() }
        hotkeyButton.onEnd = { [weak self] in self?.onHotKeyResume() }
        hotkeyButton.onCapture = { [weak self] hotkey in self?.commitHotKey(hotkey) }
        hotkeyButton.onClear = { [weak self] in self?.commitHotKey(nil) }
        hotkeyClearButton.target = self
        hotkeyClearButton.action = #selector(clearHotKey)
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
        settingsSchemePopup.target = self
        settingsSchemePopup.action = #selector(pickNamingPreset)
        if #available(macOS 26, *) {
            settingsSchemePopup.bezelStyle = .glass; settingsSchemePopup.borderShape = .capsule
        }
        let audio = CardView()
        audio.add(formRow("Input", subtitle: "Automatic uses this Mac's microphone, or a desk mic, while AirPods are connected.",
                          icon: IconTile("mic.fill", color: .systemRed), accessory: micInputPopup), separatorInset: 48)
        audio.add(formRow("Input volume", subtitle: "The level of the microphone a recording will use.",
                          icon: IconTile("speaker.wave.2.fill", color: .systemBlue),
                          accessory: hstack([micVolumeSlider, micVolumeLabel], spacing: 8)), separatorInset: 48)
        audio.add(formRow("Quality", subtitle: "The Inbox recording. Standard is 96 kbps, enough for a lecture.",
                          icon: IconTile("waveform", color: .systemPurple), accessory: audioQualityPopup), separatorInset: 48)
        page.section("Audio", audio)
        let hotkeys = CardView()
        hotkeys.add(formRow("Start recording",
                            subtitle: "Works while another app is in front. Same as Record. The same shortcut stops and saves a recording that is already running.",
                            icon: IconTile("keyboard", color: .systemIndigo),
                            accessory: hstack([hotkeyButton, hotkeyClearButton], spacing: 8)),
                    separatorInset: 48)
        page.section("Hotkeys", hotkeys, footnote: hotkeyNote)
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
        menuBar.add(formRow("Customize menu…",
                            subtitle: "Drag buttons onto the idle and recording menus, reorder them, or take them off.",
                            icon: IconTile("filemenu.and.selection", color: .systemIndigo),
                            accessory: glassButton("Open", target: self, action: #selector(customizeMenuBar))),
                    separatorInset: 48)
        page.section("Menu bar", menuBar)
        let reminder = CardView()
        reminder.add(formRow("Ask to record on this Mac when a class starts", subtitle: "A banner at the top right, with no sound.",
                             icon: IconTile("bell.badge.fill", color: .systemRed), accessory: reminderSwitch), separatorInset: 48)
        reminder.add(formRow("Ask", icon: IconTile("timer", color: .systemOrange), accessory: reminderDelay), separatorInset: 48)
        page.section("Record reminder", reminder)
        page.section("Naming scheme", settingsSchemeCard, footnote: settingsSchemeNote)

        let setup = CardView()
        setup.add(formRow("Rerun onboarding…", subtitle: "Watch how a recording becomes a transcript.",
                          icon: IconTile("play.circle.fill", color: .systemBlue),
                          accessory: glassButton("Show", target: self, action: #selector(replayOnboardingClicked))), separatorInset: 48)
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
        setup.add(formRow("Factory reset…", subtitle: "Put every setting back to how Lectern shipped. Recordings and transcripts stay.",
                          icon: IconTile("arrow.counterclockwise", color: .systemRed),
                          accessory: glassButton("Reset", role: .destructive, target: self, action: #selector(factoryResetClicked))),
                  separatorInset: 48)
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
    @objc private func replayOnboardingClicked() { onReplayOnboarding() }
    @objc private func moreClicked() { onMore() }
    @objc private func advancedClicked() { onAdvanced() }
    @objc private func updatesClicked() { onCheckForUpdates() }
    @objc private func factoryResetClicked() { onFactoryReset() }

    /// After Settings → Factory reset…: drop typed Canvas secrets and refill every page from the defaults.
    func reloadAfterFactoryReset() {
        canvasURLDraft = ""
        canvasTokenDraft = ""
        canvasTokenField.stringValue = ""
        canvasURLField.stringValue = ""
        canvasNote = ""
        fillAllPages()
    }

    /// Switches, popups, hotkey, and the icon picker. Does not rebuild Models or Settings cards.
    private func syncSettingsControls() {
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
        menuBarEditorWindow?.sync()
        syncMicInputPopup()
        syncMicVolume()
        if let i = AudioPref.qualities.firstIndex(where: { $0.id == AudioPref.quality }) {
            audioQualityPopup.selectItem(at: i)
        }
        syncHotKey()
        iconPicker.sync()
    }

    private func modelChoiceRebuildKey() -> String {
        let ids = currentModelIds()
        return "\(ids.fast)\t\(ids.accurate)"
    }

    private func cloudClientsRebuildKey() -> String {
        let store = loadCloudStore()
        let clients = store.clients.map { client in
            let key = cloudHasKey(client.id) ? "1" : "0"
            return "\(client.id)\t\(client.name)\t\(client.model)\t\(client.check ?? "")\t\(key)"
        }.joined(separator: "\n")
        return "\(store.draft ?? "")\t\(store.accurate ?? "")\n\(clients)"
    }

    private func namingSchemeRebuildKey() -> String {
        let scheme = loadNamingScheme()
        return "\(scheme.preset)\t\(scheme.tokens.joined(separator: "\u{1e}"))"
    }

    private func downloadInputsRebuildKey() -> String {
        let ids = currentModelIds()
        return "\(ids.fast)\t\(ids.accurate)\t\(currentDiarizer())\t\(accurateHost())\t\(namerBusy ? "1" : "0")"
    }

    private func modelsRebuildKey() -> String {
        [modelsRestKey(), namingSchemeRebuildKey()].joined(separator: "\n")
    }

    /// Everything Models shows except the naming scheme, which an edit can refresh by itself.
    private func modelsRestKey() -> String {
        [modelChoiceRebuildKey(), cloudClientsRebuildKey(), downloadInputsRebuildKey(),
         catalog == nil ? "0" : "1"].joined(separator: "\n")
    }

    private func settingsRebuildKey() -> String {
        namingSchemeRebuildKey()
    }

    /// Marketplace, cloud clients, naming, lecture naming, and On this Mac.
    private func rebuildModelsPage() {
        fillModelsSchemeCard()
        refreshNamer()
        refreshDownloads()
        refreshCloudClients()
        if catalog != nil { refreshMarket() }
        lastModelsRebuildKey = modelsRebuildKey()
        lastModelsRestKey = modelsRestKey()
    }

    private func rebuildSettingsPage() {
        fillSettingsSchemeCard()
        lastSettingsRebuildKey = settingsRebuildKey()
    }

    /// Opening Models rebuilds that page only when its inputs changed. Settings cards stay as they are.
    private func syncModelsPage() {
        namingSchemeWindow?.sync()
        if lastModelsRebuildKey != modelsRebuildKey() {
            rebuildModelsPage()
        } else {
            // Download files can land without those inputs changing. Keep the cached list, then read again.
            requestModelInventory()
        }
    }

    /// Opening Settings rebuilds the naming card only when the scheme changed. The marketplace stays as it is.
    private func syncSettingsPage() {
        namingSchemeWindow?.sync()
        if lastSettingsRebuildKey != settingsRebuildKey() {
            rebuildSettingsPage()
        }
    }

    private func syncSettings() {
        syncSettingsControls()
        switch current {
        case .models:
            syncModelsPage()
        case .settings:
            syncSettingsPage()
        default:
            break
        }
    }

    private func namerOption() -> ModelOption? {
        catalog?.text?.first { $0.id == "qwen3-06b" } ?? catalog?.text?.first
    }

    private func namerDownloaded() -> Bool {
        guard let inv = lastModelInventory else { return false }
        let repo = namerOption()?.mlx ?? "mlx-community/Qwen3-0.6B-4bit"
        return inv.items.contains { $0.id == "hf:\(repo)" }
    }

    private func refreshNamer() {
        namerCard.removeAllRows()
        let option = namerOption()
        let name = option?.name ?? "Qwen3-0.6B 4-bit"
        let blurb = option?.blurb ?? "Reads a lecture transcript on this Mac and writes a short topic for the file name."
        if namerBusy {
            namerNote.stringValue = "Downloading Qwen3-0.6B. Naming starts after the files land. Transcripts still finish if this fails."
            namerCard.add(formRow(name, subtitle: blurb,
                                  icon: IconTile("text.book.closed.fill", color: .systemIndigo),
                                  accessory: valueLabel("Downloading…")),
                          separatorInset: 48)
            return
        }
        if namerDownloaded() {
            namerNote.stringValue = "After a transcript exists, this model may read the lecture and fill the content pieces of the naming scheme. A title you typed stays. Nothing leaves this Mac."
            namerCard.add(formRow(name, subtitle: "On this Mac. Remove it from the list below if you no longer want local naming.",
                                  icon: IconTile("checkmark.circle.fill", color: .systemGreen),
                                  accessory: valueLabel("Downloaded")),
                          separatorInset: 48)
            return
        }
        namerNote.stringValue = "Optional. The first lecture name may download it. If it is missing or fails, Lectern keeps the current naming and still finishes the transcript."
        let download = glassButton("Download", role: .primary, size: .small, target: self, action: #selector(downloadNamer))
        download.isEnabled = env["LAUNCH_AGENTS_DIR"] == nil
        namerCard.add(formRow(name, subtitle: blurb,
                              icon: IconTile("text.book.closed.fill", color: .systemIndigo),
                              accessory: download),
                      separatorInset: 48)
    }

    @objc private func downloadNamer() {
        guard !namerBusy else { return }
        namerBusy = true
        refreshNamer()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = runNamer(["--download"])
            DispatchQueue.main.async {
                self.namerBusy = false
                if !result.ok {
                    let alert = NSAlert()
                    alert.messageText = "Could not download Qwen3-0.6B"
                    alert.informativeText = result.error
                    alert.runModal()
                }
                self.refreshNamer()
                self.refreshDownloads()
            }
        }
    }

    private func refreshScheme() {
        namingSchemeWindow?.sync()
        // Init and a dump fill both cards. A naming change rebuilds the page on screen and leaves the other until it opens.
        let fillModels = fillingAllPages || current != .settings
        let fillSettings = fillingAllPages || current != .models
        if fillModels {
            fillModelsSchemeCard()
            // Only the page on screen is known to be otherwise current. The other one is rebuilt when it opens.
            if lastModelsRebuildKey != nil {
                lastModelsRebuildKey = lastModelsRestKey == modelsRestKey() ? modelsRebuildKey() : ""
            }
        }
        if fillSettings {
            fillSettingsSchemeCard()
            if lastSettingsRebuildKey != nil { lastSettingsRebuildKey = settingsRebuildKey() }
        }
    }

    private func fillModelsSchemeCard() {
        schemeCard.removeAllRows()
        let scheme = loadNamingScheme()
        schemePopup.removeAllItems()
        for preset in namingPresets {
            schemePopup.addItem(withTitle: preset.1)
            schemePopup.lastItem?.representedObject = preset.0
        }
        if let i = namingPresets.firstIndex(where: { $0.0 == scheme.preset }) {
            schemePopup.selectItem(at: i)
        }
        schemeCard.add(formRow("Scheme", subtitle: "Pick a default, or Custom to build one from the pieces.",
                               icon: IconTile("textformat", color: .systemIndigo),
                               accessory: schemePopup),
                       separatorInset: 48)
        schemeCard.add(formRow("Preview", subtitle: namingSchemePreviewText(scheme),
                               icon: IconTile("eye", color: .systemBlue),
                               accessory: valueLabel(scheme.preset == "current" ? "Current" : "Strict")),
                       separatorInset: 48)
        schemeCard.add(formRow("Course and lecture number",
                               subtitle: namingPreview(["date", "course_code", "number"]),
                               icon: IconTile("number", color: .systemTeal),
                               accessory: scheme.preset == "course-number" ? valueLabel("In use") : marketButton(title: "Use", id: "course-number", action: #selector(useNamingPreset(_:)), primary: false)),
                       separatorInset: 48)
        schemeCard.add(formRow("Date, class, and 3-word topic",
                               subtitle: namingPreview(["date", "class", "content_3"]),
                               icon: IconTile("text.alignleft", color: .systemPurple),
                               accessory: scheme.preset == "short-topic" ? valueLabel("In use") : marketButton(title: "Use", id: "short-topic", action: #selector(useNamingPreset(_:)), primary: false)),
                       separatorInset: 48)
        schemeCard.add(formRow("Edit naming scheme…",
                               subtitle: "Type static text, and drag in blocks such as Date or Content.",
                               icon: IconTile("slider.horizontal.3", color: .systemIndigo),
                               accessory: glassButton("Open", target: self, action: #selector(editNamingScheme))),
                       separatorInset: 48)
        schemeNote.stringValue = "A title you typed stays. New recordings use this scheme. Content pieces use the lecture topic when naming can find one."
    }

    private func fillSettingsSchemeCard() {
        settingsSchemeCard.removeAllRows()
        let scheme = loadNamingScheme()
        settingsSchemeCard.add(formRow("Edit naming scheme…",
                                       subtitle: "\(namingSchemeTitle(scheme)). \(namingSchemePreviewText(scheme))",
                                       icon: IconTile("textformat", color: .systemIndigo),
                                       accessory: glassButton("Open", target: self, action: #selector(editNamingScheme))),
                               separatorInset: 48)
        settingsSchemeNote.stringValue = "Opens the naming scheme editor. A title you typed stays."
    }

    @objc private func editNamingScheme() {
        if namingSchemeWindow == nil {
            let editor = NamingSchemeEditorWindow()
            editor.onChange = { [weak self] in self?.refreshScheme() }
            namingSchemeWindow = editor
        }
        namingSchemeWindow?.show()
    }

    @objc private func useNamingPreset(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        setNamingPreset(id)
        refreshScheme()
    }

    @objc private func pickNamingPreset(_ sender: NSPopUpButton) {
        let id = sender.selectedItem?.representedObject as? String ?? "current"
        setNamingPreset(id)
        refreshScheme()
    }

    /// Paint the last inventory now, then read models.py off the main thread and update On this Mac.
    private func refreshDownloads() {
        paintDownloads(lastModelInventory)
        requestModelInventory()
    }

    private func requestModelInventory() {
        modelInventoryEpoch += 1
        let epoch = modelInventoryEpoch
        let ids = currentModelIds()
        DispatchQueue.global(qos: .userInitiated).async {
            let inv = readModelInventory(fast: ids.fast, accurate: ids.accurate)
            DispatchQueue.main.async {
                guard epoch == self.modelInventoryEpoch else { return }
                self.lastModelInventory = inv
                self.modelInventoryApplied = epoch
                self.paintDownloads(inv)
                self.refreshNamer()
            }
        }
    }

    /// Self-test dumps need the real On this Mac list. Spin the run loop until the background inventory lands.
    private func waitForModelInventory() {
        if modelInventoryEpoch == 0 { refreshDownloads() }
        while modelInventoryApplied < modelInventoryEpoch {
            RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
        }
    }

    private func paintDownloads(_ inv: ModelInventory?) {
        downloadsCard.removeAllRows()
        guard let inv else {
            downloadsNote.stringValue = "Reading downloaded models…"
            downloadsCard.add(formRow("Reading downloads…",
                                      subtitle: "The list comes from models.py next to the pipeline."),
                              separatorInset: 48)
            return
        }
        if let error = inv.error, !error.isEmpty {
            downloadsNote.stringValue = error
            downloadsCard.add(formRow("Could not read downloaded models",
                                      subtitle: "The list comes from models.py next to the pipeline."),
                              separatorInset: 48)
            return
        }
        if inv.items.isEmpty {
            downloadsNote.stringValue = "Lectern downloads the models it needs. Unused downloads stay until you remove them here."
            downloadsCard.add(formRow("Nothing downloaded yet",
                                      subtitle: "Draft models, the accurate pass, speaker labels, and lecture naming appear here after they land.",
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
        } else if let inv = lastModelInventory {
            lastModelInventory = ModelInventory(total: inv.total, unused: inv.unused, unusedBytes: inv.unusedBytes,
                                                items: inv.items.filter { $0.id != id }, error: inv.error)
        }
        refreshDownloads()
    }

    @objc private func removeUnusedDownloads() {
        guard let inv = lastModelInventory, inv.unusedBytes > 0 else { return }
        // Set up… downloads a pair that is not in the settings yet, so prune would call
        // it unused and delete it while it arrives.
        if (NSApp.delegate as? App)?.setupIsDownloading == true {
            let alert = NSAlert()
            alert.messageText = "Set up… is still downloading models"
            alert.informativeText = "Remove unused downloads when that has finished."
            alert.runModal()
            return
        }
        guard confirmRemove("Remove unused downloads?",
                            "This frees \(inv.unused). Models in use stay. A removed model downloads again the next time it is needed.") else { return }
        let ids = currentModelIds()
        let result = runModelsPy(["prune"] + modelInventoryArgs(fast: ids.fast, accurate: ids.accurate))
        if !result.ok {
            let alert = NSAlert()
            alert.messageText = "Could not remove unused downloads"
            alert.informativeText = result.error
            alert.runModal()
        } else {
            lastModelInventory = ModelInventory(total: inv.total, unused: inv.unused, unusedBytes: 0,
                                                items: inv.items.filter { !($0.canRemove && $0.status != "In use") },
                                                error: inv.error)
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

    @objc private func customizeMenuBar() {
        if menuBarEditorWindow == nil {
            let editor = MenuBarEditorWindow()
            editor.onChange = { [weak self] in
                self?.onMenuBarChange()
                self?.syncSettings()
            }
            menuBarEditorWindow = editor
        }
        menuBarEditorWindow?.show()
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

    private func syncHotKey() {
        let stored = HotkeyPref.stored
        hotkeyButton.show(stored)
        hotkeyClearButton.isEnabled = stored != nil
        if !hotkeyError.isEmpty {
            hotkeyNote.stringValue = hotkeyError
        } else if let launch = RecordHotKeyCenter.shared.lastError, !launch.isEmpty {
            hotkeyNote.stringValue = launch
        } else if let stored {
            hotkeyNote.stringValue = "\(HotkeyPref.display(stored)) starts a microphone recording from any app. File → Record stays ⌘R while Lectern is open. Click the shortcut, then press a new one. Clear removes it."
        } else {
            hotkeyNote.stringValue = "No global shortcut. Click None, then press a shortcut with Control, Option, or Command. File → Record stays ⌘R while Lectern is open."
        }
    }

    /// Register first. A taken shortcut leaves the previous one in place and says so.
    private func commitHotKey(_ hotkey: RecordHotKey?) {
        if RecordHotKeyCenter.shared.apply(hotkey) {
            HotkeyPref.save(hotkey)
            hotkeyError = ""
        } else {
            hotkeyError = RecordHotKeyCenter.shared.lastError
                ?? "That shortcut could not be registered. The previous shortcut is unchanged."
        }
        syncHotKey()
    }

    @objc private func clearHotKey() {
        commitHotKey(nil)
    }

    // MARK: filling and showing

    /// Fill the window from a status just read (it can take a moment, so that happens off the main thread).
    /// Overview and the page on screen update now. Other pages wait until they are opened.
    func fill(_ s: PipelineStatus) {
        lastStatus = s
        fillOverview(s)
        fillVisiblePage()
    }

    /// Self-test dumps every page, so those builds still fill the whole window.
    func fillAllPages() {
        fillOverview(lastStatus)
        fillJobs(lastStatus)
        fillLectures(lastStatus)
        fillSchedule()
        fillDictionary()
        fillIntegrations()
        fillingAllPages = true
        syncSettingsControls()
        namingSchemeWindow?.sync()
        rebuildModelsPage()
        rebuildSettingsPage()
        fillingAllPages = false
    }

    private func fillVisiblePage() {
        switch current {
        case .overview:
            break
        case .jobs:
            fillJobs(lastStatus)
        case .lectures:
            fillLectures(lastStatus)
        case .schedule:
            fillSchedule()
        case .dictionary:
            fillDictionary()
        case .models:
            syncSettingsControls()
            syncModelsPage()
        case .integrations:
            fillIntegrations()
        case .settings:
            syncSettingsControls()
            syncSettingsPage()
        }
    }

    private func refresh() {
        refreshCount += 1
        let count = refreshCount
        DispatchQueue.global(qos: .userInitiated).async {
            let s = readPipelineStatus()
            DispatchQueue.main.async {
                guard count == self.refreshCount else { return }
                self.fill(s)
            }
        }
        scanMissed()
    }

    /// The first scan reads every transcript, so the pages do not wait for it, and one runs at a time.
    /// What it finds is always used: a newer refresh only asks for another scan after it.
    private func scanMissed() {
        if missedScanning { missedScanWanted = true; return }
        missedScanning = true
        let scan = missedWork()
        DispatchQueue.global(qos: .utility).async {
            let missed = scan()
            DispatchQueue.main.async {
                self.missedScanning = false
                let shown = self.missedList.map { $0.key + $0.label }
                self.missedList = missed
                if self.window.isVisible, missed.map({ $0.key + $0.label }) != shown { self.fill(self.lastStatus) }
                if self.missedScanWanted {
                    self.missedScanWanted = false
                    if self.window.isVisible { self.scanMissed() }
                }
            }
        }
    }

    /// The missed list and the pages in one go, for a self-test that dumps the window right after.
    func fillNow(_ s: PipelineStatus) {
        missedList = missedWork()()
        fill(s)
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
        onWindowShown()
    }

    /// Rebuild after something the app did, such as an accurate pass starting or finishing.
    func noteChange() {
        guard window.isVisible else { return }
        refresh()
    }

    func windowWillClose(_: Notification) {
        timer?.invalidate(); timer = nil
        liveTimer?.invalidate(); liveTimer = nil
        hideDraftToast()
        onWindowClosed()
    }

    /// A small card at the top right of the window: the draft now running, or that it is ready.
    func showDraftToast(title: String, body: String, openTitle: String?) {
        hideDraftToast()
        guard let host = window.contentView else { return }
        let heading = label(title, size: 13, weight: .semibold)
        heading.lineBreakMode = .byTruncatingTail
        let detail = wrappingLabel(body, size: 12, color: .secondaryLabelColor)
        var buttons: [NSView] = []
        if let openTitle {
            buttons.append(glassButton(openTitle, role: .primary, size: .small, target: self, action: #selector(draftToastOpenClicked)))
        }
        buttons.append(glassButton("Close", size: .small, target: self, action: #selector(draftToastCloseClicked)))
        let actions = hstack([spacer()] + buttons, spacing: 8)
        let stack = vstack([heading, detail, actions], spacing: 8)
        stack.alignment = .leading
        actions.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        let card = glassSurface(stack, radius: 14, padding: 12)
        card.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(card, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: host.safeAreaLayoutGuide.topAnchor, constant: 10),
            card.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -12),
            card.widthAnchor.constraint(equalToConstant: 280),
        ])
        draftToast = card
    }

    func hideDraftToast() {
        draftToast?.removeFromSuperview()
        draftToast = nil
    }

    /// Self-test: the toast's words, or empty when none is showing.
    var hasDraftToast: Bool { draftToast != nil }

    func draftToastDump() -> String {
        guard let toast = draftToast else { return "" }
        var lines: [String] = []
        func walk(_ v: NSView) {
            if let t = v as? NSTextField, !t.stringValue.isEmpty { lines.append(t.stringValue) }
            else if let b = v as? NSButton, !b.title.isEmpty { lines.append(b.title) }
            v.subviews.forEach(walk)
        }
        walk(toast)
        return lines.joined(separator: "\n")
    }

    @objc private func draftToastOpenClicked() { onDraftToastOpen() }
    @objc private func draftToastCloseClicked() { onDraftToastClose() }

    /// Self-test: every piece of text on every page, and pictures (no screen-recording permission needed):
    /// `image` is the window on its first page, and next to it one PNG per page.
    func dump(toText text: URL, image: URL) {
        fillAllPages()
        waitForModelInventory()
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
            lines.append("[\(p.title)]")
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

    /// Self-test: the Lectures page's Copy, drag and Share, and the Draft/Final badges (RecordingBrowser.selftestActions).
    func selftestLectureActions(to url: URL) {
        try? (recordings.selftestActions().joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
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

    /// UI test: fill from the fixture files and lay the window out off screen.
    func uitestPrepare() {
        fill(PipelineStatus(health: ["Checking…"]))
        fillNow(readPipelineStatus())
        window.appearance = NSAppearance(named: .aqua)
        window.setContentSize(NSSize(width: 900, height: 640))
        window.contentView?.layoutSubtreeIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()
    }

    func uitestSelect(_ page: Page) {
        select(page)
        window.contentView?.layoutSubtreeIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()
    }

    func uitestSearch(_ query: String) {
        recordings.uitestSearch(query)
        window.contentView?.layoutSubtreeIfNeeded()
    }

    func uitestOpenLecture(row: Int) {
        recordings.uitestOpenRow(row)
        window.contentView?.layoutSubtreeIfNeeded()
    }

    func uitestSeekFirstWord() -> Double? {
        recordings.uitestSeekFirstWord()
    }

    func uitestPlayerTime() -> Double {
        recordings.uitestPlayerTime()
    }

    func uitestLectureText() -> String {
        recordings.dumpLines().joined(separator: "\n")
    }

    func uitestPageText() -> String {
        if current == .lectures { return recordings.dumpLines().joined(separator: "\n") }
        // The page's own words only. Its title is not in here, so a blank page fails its check.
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
        walk(pages[current]!.column)
        return lines.joined(separator: "\n")
    }

    /// Picture of the page on screen, without walking every other page.
    func uitestSnapshot(image: URL) {
        window.appearance = NSAppearance(named: .aqua)
        let view: NSView = current == .lectures ? recordings : (pages[current]!.scroll.documentView ?? window.contentView!)
        view.layoutSubtreeIfNeeded()
        view.layoutSubtreeIfNeeded()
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
        try? rep.representation(using: .png, properties: [:])?.write(to: image)
        let windowURL = image.deletingLastPathComponent()
            .appendingPathComponent(image.deletingPathExtension().lastPathComponent + "-window.png")
        dumpWindowImage(window, windowURL)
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

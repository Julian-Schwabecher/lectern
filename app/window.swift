// The Lectern window: a sidebar (Today, Schedule, Activity, then the lectures by class) beside one page at a time, with
// search and Record in the toolbar. Today, Activity, the week and the lectures are drawn in files of their own (today.swift,
// activity.swift, week.swift, library.swift). This file has the window around them, Schedule, and the panes of Settings,
// which open in a window of their own (settings_window.swift).
// On macOS 26 and later the sidebar and toolbar are Liquid Glass.
// What it shows comes from the pipeline's own files (readPipelineStatus) and from the app (live, the hooks below);
// it writes only the settings it shows (reminder, audio, menu bar, hotkey, model choice).
import Cocoa

/// The window accepts a file dropped on it: a recording for the Inbox, or a schedule.
class DropView: NSView {
    var onDrop: (URL) -> Void = { _ in }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        // A transcript dragged out of the list starts in this app. It is not something to add.
        guard sender.draggingSource == nil else { return [] }
        return sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) ? .copy : []
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else { return false }
        for url in urls { onDrop(url) }
        return true
    }
}

/// The pages of the window, then the panes of Settings.
enum Page: Int, CaseIterable {
    case today, schedule, activity, lectures
    case general, recording, menuBar, models, dictionary, integrations, account
    static let main: [Page] = [.today, .schedule, .activity, .lectures]
    /// Account is only there when this copy of Lectern knows a server.
    static var settings: [Page] { [.general, .recording, .menuBar, .models, .dictionary, .integrations] + (accountShown ? [.account] : []) }
    static var shown: [Page] { main + settings }
    var inSettings: Bool { !Self.main.contains(self) }
    var title: String {
        ["Today", "Schedule", "Activity", "Lectures", "General", "Recording", "Menu bar", "Models", "Dictionary", "Integrations", "Account"][rawValue]
    }
    var symbol: String {
        ["sun.max", "calendar", "arrow.triangle.2.circlepath", "doc.text", "gearshape", "mic", "menubar.rectangle", "cpu", "character.book.closed", "puzzlepiece.extension", "person.crop.circle"][rawValue]
    }
}

/// One page: a scroll view whose document is a centred column of cards. The page's name is the window's title.
final class PageView {
    let scroll = NSScrollView()
    let column = NSStackView()

    init() {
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
        // Fill the page, but below 270, the priority at which the sidebar keeps its width. Anything stronger makes the
        // sidebar wider when the page has more room than the column takes.
        let width = column.widthAnchor.constraint(equalTo: doc.widthAnchor, constant: -64)
        width.priority = .init(265)
        // Never wider than the page: then the sidebar gives way. Below 500, at which the window keeps its size.
        let fits = column.widthAnchor.constraint(lessThanOrEqualTo: doc.widthAnchor, constant: -40)
        fits.priority = .init(490)
        NSLayoutConstraint.activate([
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            column.topAnchor.constraint(equalTo: doc.topAnchor, constant: 12),
            column.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -28),
            column.centerXAnchor.constraint(equalTo: doc.centerXAnchor),
            column.widthAnchor.constraint(lessThanOrEqualToConstant: 720),
            width, fits,
        ])
    }

    /// Adds a view across the column. after: the room below it.
    func add(_ v: NSView, after: CGFloat = 10) {
        column.addArrangedSubview(v)
        v.translatesAutoresizingMaskIntoConstraints = false
        if v is CardView || v is NSStackView || v is DropZone || v is FlowView { v.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
        column.setCustomSpacing(after, after: v)
    }

    /// A card with its title above it. after: the room below the section.
    func section(_ title: String?, _ card: NSView, footnote: NSView? = nil, after: CGFloat = 22) {
        if let title {
            let t = sectionTitle(title)
            let pad = hstack([t], spacing: 0)
            pad.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 0)
            add(pad, after: 6)
        }
        add(card, after: footnote == nil ? after : 6)
        if let footnote {
            let pad = hstack([footnote], spacing: 0)
            pad.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
            footnote.translatesAutoresizingMaskIntoConstraints = false
            footnote.widthAnchor.constraint(equalTo: pad.widthAnchor, constant: -8).isActive = true
            add(pad, after: after)
        }
    }

    /// A section's title with a link at its end.
    func header(_ title: String, link: String, action: @escaping () -> Void) {
        let go = LinkText(link, action)
        let row = hstack([sectionTitle(title), spacer(), go], spacing: 8)
        row.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        add(row, after: 6)
    }

    /// A quiet line under a card, with the way to act on it.
    func note(_ text: String, link: String? = nil, after: CGFloat = 24, action: @escaping () -> Void = {}) {
        let words = label(text, size: 12, color: .secondaryLabelColor)
        words.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = hstack([words] + (link.map { [LinkText($0, action)] } ?? []) + [spacer()], spacing: 6)
        row.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        add(row, after: after)
    }

    func clear() {
        column.arrangedSubviews.forEach { $0.removeFromSuperview() }
    }
}

/// A row of the sidebar. A class's dot or icon turns white while its row is selected.
final class SideCell: NSTableCellView {
    var plainImage: NSImage?
    var selectedImage: NSImage?
    /// How many recordings failed, in a colour of its own.
    var alert: NSTextField? { didSet { alertColor = alert?.textColor } }
    private var alertColor: NSColor?
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            let selected = backgroundStyle == .emphasized
            if let selectedImage { imageView?.image = selected ? selectedImage : plainImage }
            alert?.textColor = selected ? .alternateSelectedControlTextColor : alertColor
        }
    }
}

/// A link that runs a closure.
final class LinkText: NSButton {
    private let run: () -> Void
    init(_ title: String, _ run: @escaping () -> Void) {
        self.run = run
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        font = .systemFont(ofSize: 12)
        contentTintColor = .linkColor
        target = self
        action = #selector(clicked)
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func clicked() { run() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

/// The whole window takes a dropped file. While one is over it, it says what will happen.
final class WindowDrop: DropView {
    private var cover: NSView?
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let op = super.draggingEntered(sender)
        if op != [] { show() }
        return op
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { hide() }
    override func draggingEnded(_ sender: NSDraggingInfo) { hide() }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        hide()
        return super.performDragOperation(sender)
    }
    private func hide() { cover?.removeFromSuperview(); cover = nil }
    /// The page has a row on screen that takes the file for one class.
    private static func hasClassRow(_ view: NSView) -> Bool {
        if view is ClassDrop { return !view.isHiddenOrHasHiddenAncestor && !view.visibleRect.isEmpty }
        return view.subviews.contains(where: hasClassRow)
    }
    private func show() {
        guard cover == nil else { return }
        if Self.hasClassRow(self) {
            let edge = DropCover()
            edge.sheet = false
            edge.translatesAutoresizingMaskIntoConstraints = false
            addSubview(edge)
            NSLayoutConstraint.activate([
                edge.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor), edge.bottomAnchor.constraint(equalTo: bottomAnchor),
                edge.leadingAnchor.constraint(equalTo: leadingAnchor), edge.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
            cover = edge
            return
        }
        let icon = NSImageView(image: quietSymbol("square.and.arrow.down", size: 34)!)
        icon.contentTintColor = .controlAccentColor
        let words = vstack([icon, label("Drop to add", size: 17, weight: .semibold),
                            label("A recording is transcribed. A photo, PDF or calendar file is read as a timetable.", size: 12, color: .secondaryLabelColor)],
                           spacing: 8, align: .centerX)
        let sheet = DropCover()
        for v in [sheet, words] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
        sheet.addSubview(words)
        addSubview(sheet)
        NSLayoutConstraint.activate([
            sheet.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor), sheet.bottomAnchor.constraint(equalTo: bottomAnchor),
            sheet.leadingAnchor.constraint(equalTo: leadingAnchor), sheet.trailingAnchor.constraint(equalTo: trailingAnchor),
            words.centerXAnchor.constraint(equalTo: sheet.centerXAnchor), words.centerYAnchor.constraint(equalTo: sheet.centerYAnchor),
        ])
        cover = sheet
    }
}

/// The row of a missed class. It takes a file for that class, and says so while one is over it.
final class ClassDrop: DropView {
    private let words: String
    private var cover: NSView?
    init(_ words: String) {
        self.words = words
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let op = super.draggingEntered(sender)
        if op != [] { show() }
        return op
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { hide() }
    override func draggingEnded(_ sender: NSDraggingInfo) { hide() }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        hide()
        return super.performDragOperation(sender)
    }
    private func hide() { cover?.removeFromSuperview(); cover = nil }
    private func show() {
        guard cover == nil else { return }
        let sheet = DropCover()
        sheet.inset = 1
        let text = label(words, weight: .semibold)
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for v in [sheet, text] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
        sheet.addSubview(text)
        addSubview(sheet)
        NSLayoutConstraint.activate([
            sheet.topAnchor.constraint(equalTo: topAnchor), sheet.bottomAnchor.constraint(equalTo: bottomAnchor),
            sheet.leadingAnchor.constraint(equalTo: leadingAnchor), sheet.trailingAnchor.constraint(equalTo: trailingAnchor),
            text.centerXAnchor.constraint(equalTo: sheet.centerXAnchor), text.centerYAnchor.constraint(equalTo: sheet.centerYAnchor),
            text.widthAnchor.constraint(lessThanOrEqualTo: sheet.widthAnchor, constant: -24),
        ])
        cover = sheet
    }
}

final class DropCover: NSView {
    var inset: CGFloat = 14
    /// Off: only the dashed edge, with the page readable under it.
    var sheet = true
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        let radius = min(inset + 8, 14)
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: radius, yRadius: radius)
        if sheet {
            NSColor.windowBackgroundColor.withAlphaComponent(0.94).setFill()
            bounds.fill()
            NSColor.controlAccentColor.withAlphaComponent(0.08).setFill()
            edge.fill()
        }
        edge.lineWidth = 2
        edge.setLineDash([8, 5], count: 2, phase: 0)
        NSColor.controlAccentColor.setStroke()
        edge.stroke()
    }
}

final class StatusWindow: NSObject, NSWindowDelegate, NSToolbarDelegate, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate,
                          NSSearchFieldDelegate, @unchecked Sendable {
    let window: NSWindow
    private let split = NSSplitViewController()
    private let sidebar = NSTableView()
    private let detail = NSViewController()
    private var pages: [Page: PageView] = [:]
    let recordings = RecordingBrowser()
    private lazy var today = TodayPage(owner: self)
    private lazy var activity = ActivityPage(owner: self)
    private(set) var current: Page = .today
    /// What the sidebar lists. Only rebuilt when a class or a count changed.
    private enum Side: Equatable { case page(Page), heading(String), lectures(String?, Int) }
    private var side: [Side] = []
    private var sideSync = false
    private(set) lazy var settingsWindow: SettingsWindow = {
        let w = SettingsWindow(Dictionary(uniqueKeysWithValues: Page.allCases.filter(\.inSettings).map { ($0, pages[$0]!.scroll) }))
        w.onSelect = { [weak self] page in self?.fillPage(page) }
        w.onDrop = { [weak self] url in self?.onFile(url) }
        w.onLeaveAccount = { [weak self] in MainActor.assumeIsolated { self?.accountCard.closed() } }
        settingsMade = w
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w.window, queue: .main) { [weak self] _ in
            guard let self, !self.window.isVisible, !self.window.isMiniaturized, self.handOverWindow?.window.isVisible != true else { return }
            self.timer?.invalidate(); self.timer = nil
        }
        watchSight(of: w.window)
        return w
    }()
    /// Nil until Settings is opened for the first time.
    private var settingsMade: SettingsWindow?
    private var timer: Timer?
    private var liveTimer: Timer?
    /// Whether each of the two left something out because no window could be seen.
    private var refreshOwed = false, liveOwed = false
    private(set) var lastStatus = PipelineStatus(health: ["Checking…"]) { didSet { keptLectures = nil } }
    private var keptLectures: [String: PipelineStatus.Lecture]?
    private var draftToast: NSView?
    /// What waits, failed or is transcribed is not what it was at the last look.
    var onFilesChanged: () -> Void = {}
    var onDraftToastOpen: () -> Void = {}
    var onDraftToastClose: () -> Void = {}
    var onWindowClosed: () -> Void = {}
    var onWindowShown: () -> Void = {}
    private var recordItem: NSMenuToolbarItem?
    private var handOverItem: NSToolbarItem?
    private var searchItem: NSSearchToolbarItem?
    private var recordShown: String?
    /// First day of the week Schedule shows. Nil means this one.
    private var weekShown: Date?
    private var weekView: WeekView?
    private var slotPopover: NSPopover?
    /// Schedule has something new to show once the popover over it is closed.
    private var scheduleWaits = false
    /// What Schedule shows now, for the same reason as on Today: a refresh comes every 15 seconds.
    private struct ScheduleShown: Equatable {
        var all: [ClassSlot], upcoming: [ClassSlot], missed: [ClassSlot], names: [String]
        /// Of the classes in the week that shows.
        var states: [String]
        var week: Date?, month: Date?, day: Date?
        var today: Date, listOpen: Bool, texts: [String], flags: [Bool]
        var firstWeekday = localCalendar.firstWeekday   // macOS can change it while the window is open
    }
    private var scheduleShown: ScheduleShown?
    private weak var missedTitle: NSView?
    /// The Schedule page's class list. Open until the header is clicked; a refresh keeps that choice.
    private var classListOpen = true
    /// The Integrations Canvas class list. Open until the header is clicked; a refresh keeps that choice.
    private var canvasClassListOpen = true
    let phoneCard = PhoneCard()
    // Canvas, kept across the 15 s refresh so a pasted token is not wiped.
    private let canvasURLField = NSTextField()
    private let canvasTokenField = NSSecureTextField()
    private var canvasBusy = false
    private var canvasNote = ""
    /// Kept across a Schedule rebuild: NSSecureTextField drops its value when it leaves the view.
    private var canvasURLDraft = ""
    private var canvasTokenDraft = ""
    private let accountCard = MainActor.assumeIsolated { AccountCard() }
    private var dictionaryBusy = false
    private var dictionaryNote = ""
    /// What Dictionary shows now. Like Today, it is only built again when something in it changed.
    private struct DictionaryShown: Equatable {
        var dicts: [ClassDictionary], models: ModelLanguages, busy: Bool, note: String
    }
    private var dictionaryShown: DictionaryShown?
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
    private let settingsSchemeCard = CardView()
    private let settingsSchemeNote = wrappingLabel(" ", size: 11, color: .secondaryLabelColor)
    private let settingsSchemePopup = NSPopUpButton()
    private var namingSchemeWindow: NamingSchemeEditorWindow?
    private let micInputPopup = NSPopUpButton()
    private var micInputUIDs: [String] = []
    private let micVolumeSlider = NSSlider(value: 0.5, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let micVolumeLabel = valueLabel("—")
    private let softenSwitch = NSSwitch()
    private let micModeLabel = valueLabel(MicMode.standard.title)
    private let audioQualityPopup = NSPopUpButton()
    private let hotkeyButton = HotkeyRecorderButton()
    private let hotkeyClearButton = glassButton("Clear", target: nil, action: nil)
    private let hotkeyNote = wrappingLabel(" ", size: 11, color: .secondaryLabelColor)
    private var hotkeyError = ""
    private let catalog: ModelCatalog?
    private let macCard = CardView()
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
    let lecternCloud = LecternCloudCard()
    private let cloudClientsCard = CardView()
    private let cloudNote = wrappingLabel(" ", size: 11, color: .secondaryLabelColor)
    private let cloudDraftPopup = NSPopUpButton()
    private let cloudAccuratePopup = NSPopUpButton()
    private lazy var iconPicker = AppIconPicker()
    /// When the draft is written, the GPU machine, Claude and class times.
    let more = MoreSettings()
    private static let delays = [0, 2, 5, 10, 15]
    private static let recordID = NSToolbarItem.Identifier("record")
    private static let searchID = NSToolbarItem.Identifier("search")
    private static let handOverID = NSToolbarItem.Identifier("handOver")

    /// What only the app knows: the recording in progress, its last message, the next class.
    var live: () -> (recording: String, message: String, next: String) = { ("", "", "") }
    /// The overnight model waits for another network than this hotspot, unless someone wants it now.
    var downloadWaits: () -> Bool = { false }
    var onDownloadNow: () -> Void = {}
    /// Something was recorded while nobody has said where recordings go. It waits for that.
    var folderWaits: () -> Bool = { false }
    /// Nobody has chosen the recordings folder yet.
    var folderIsOpen: () -> Bool = { false }
    /// What the app last said about the accurate pass, for Activity: that it runs, how it ended, or why it did not
    /// start. Today can have something more urgent to say.
    var passMessage: () -> String = { "" }
    var liveClass: () -> LiveClass = { LiveClass() }
    /// dB of the sound arriving now.
    var liveLevel: () -> Float = { -160 }
    /// Classes still ahead, soonest first.
    var upcomingSlots: () -> [ClassSlot] = { [] }
    /// The whole timetable that is known: last month, this one, and the next 14 days.
    var timetable: () -> [ClassSlot] = { [] }
    /// The slot of the class being recorded.
    var recordingSlot: () -> ClassSlot? = { nil }
    /// Which classes of the timetable have a recording and which ended without one.
    /// Called on the main thread for a snapshot of the timetable; the closure it returns reads the library.
    var classScan: () -> (() -> ClassScan) = { { ClassScan() } }
    private(set) var scan = ClassScan()
    /// Classes whose recording was saved after the last scan began.
    private var savedSlots: Set<String> = []
    /// The classes of recordings that are being saved: they are not missed.
    var savingSlots: () -> Set<String> = { [] }
    private var missedList: [ClassSlot] { scan.missed }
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
    /// There are no class times because nobody has given any yet.
    var scheduleIsNew: () -> Bool = { false }
    /// macOS was told not to let Lectern read the calendar, and class times come from there.
    /// Asked for every second: nothing in it may wait.
    var calendarRefused: () -> Bool = { false }
    var onRefresh: () -> Void = {}
    static let calendarClosed = (title: "Lectern can't read your calendar",
                                 about: "macOS doesn't allow it. Change that in System Settings → Privacy & Security → Calendars, or add a timetable.")
    var onClear: () -> Void = {}
    var onFile: (URL) -> Void = { _ in }
    // What the window's buttons do: the app's own menu actions.
    var classNames: () -> [String] = { [] }
    var onRecord: (String?) -> Void = { _ in }   // a class name, or nil to ask for a name
    var onRecordSystem: (String?) -> Void = { _ in }   // this Mac's audio, not the microphone
    var onRecordNew: (Bool) -> Void = { _ in }   // named after what is said, whatever class is on; true for this Mac's audio
    var onRecordEvent: (Bool) -> Void = { _ in }   // a one-off; true for this Mac's audio
    var onStop: () -> Void = {}
    var unsaved: () -> [UnsavedRow] = { [] }
    var onUnsaved: (String) -> Void = { _ in }
    var onMark: (String) -> Void = { _ in }
    var onAddSlides: () -> Void = {}
    var recordingSlides: () -> String = { "" }
    var onSetup: () -> Void = {}
    var onReplayOnboarding: () -> Void = {}
    var onAdvanced: () -> Void = {}
    var onFactoryReset: () -> Void = {}
    var onRunAccurate: () -> Void = {}
    var accurateRunning: () -> Bool = { false }
    var onOpenTranscripts: () -> Void = {}
    var onOpenInbox: () -> Void = {}
    var onOpenLog: () -> Void = {}
    var onReveal: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }

    override init() {
        catalog = loadModelCatalog()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.delegate = self
        watchSight(of: window)
        NotificationCenter.default.addObserver(forName: LecternShelf.settingsSynced, object: nil, queue: .main) { [weak self] _ in self?.settingsCame() }
        window.minSize = NSSize(width: 780, height: 500)
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.autorecalculatesKeyViewLoop = true   // pages are rebuilt while the window is up
        for p in Page.allCases where p.inSettings || p == .schedule { pages[p] = PageView() }
        pages[.account]!.add(accountCard.view)
        pages[.today] = today.page
        pages[.activity] = activity.page
        let toolbar = NSToolbar(identifier: "LecternToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar

        recordings.onRecord = { [weak self] in self?.recordHere() }
        recordings.onDeleted = { [weak self] in self?.refresh() }
        recordings.onHandOver = { [weak self] lecture in self?.handOver(only: lecture) }
        let holder = WindowDrop()
        holder.onDrop = { [weak self] url in self?.onFile(url) }
        detail.view = holder
        let side = NSViewController()
        let sideDrop = DropView(), list = sidebarScroll()
        sideDrop.onDrop = { [weak self] url in self?.onFile(url) }
        list.translatesAutoresizingMaskIntoConstraints = false
        settingsButton.translatesAutoresizingMaskIntoConstraints = false
        sideDrop.addSubview(list)
        sideDrop.addSubview(settingsButton)
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: sideDrop.topAnchor), list.bottomAnchor.constraint(equalTo: settingsButton.topAnchor, constant: -6),
            list.leadingAnchor.constraint(equalTo: sideDrop.leadingAnchor), list.trailingAnchor.constraint(equalTo: sideDrop.trailingAnchor),
            settingsButton.leadingAnchor.constraint(equalTo: sideDrop.leadingAnchor, constant: 8),
            settingsButton.trailingAnchor.constraint(equalTo: sideDrop.trailingAnchor, constant: -8),
            settingsButton.bottomAnchor.constraint(equalTo: sideDrop.bottomAnchor, constant: -10),
            settingsButton.heightAnchor.constraint(equalToConstant: 28),
        ])
        side.view = sideDrop
        let sideItem = NSSplitViewItem(sidebarWithViewController: side)
        sideItem.minimumThickness = 190
        sideItem.maximumThickness = 280
        sideItem.canCollapse = true
        let mainItem = NSSplitViewItem(viewController: detail)
        mainItem.minimumThickness = 460
        split.addSplitViewItem(sideItem)
        split.addSplitViewItem(mainItem)
        // The same width on every page, until it is dragged.
        sideItem.holdingPriority = .init(270)
        if Self.keepsFrame { split.splitView.autosaveName = "LecternSidebar" }
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1180, height: 760))
        window.contentView?.layoutSubtreeIfNeeded()
        if !Self.keepsFrame || UserDefaults.standard.object(forKey: "NSSplitView Subview Frames LecternSidebar") == nil { split.splitView.setPosition(216, ofDividerAt: 0) }
        syncSidebar()
        select(.today)
        // Last: setting the first size above would be saved over the frame the window was left at.
        if Self.keepsFrame {
            if !window.setFrameUsingName(Self.frameName) {
                if let room = NSScreen.main?.visibleFrame.size {
                    window.setContentSize(NSSize(width: min(1180, room.width), height: min(760, room.height)))
                }
                window.center()
            }
            window.setFrameAutosaveName(Self.frameName)
        }
    }
    /// The window of before the redesign had another shape, so its saved frame is not used.
    private static let frameName = "LecternWindow"
    /// A test or the demo sizes the window for its pictures, and must not leave that size to the user.
    private static let keepsFrame = !CommandLine.arguments.contains { $0.hasPrefix("--selftest") || $0.hasPrefix("--uitest") }

    /// What the app said last, on a page. With Download now while the overnight model waits for another network, and Choose…
    /// while a recording waits for the first question.
    func messageLine(_ message: String) -> NSView {
        var row = [wrappingLabel(message, size: 12, color: .secondaryLabelColor) as NSView]
        if downloadWaits() || folderWaits() {
            let now = downloadWaits() ? linkButton("Download now", target: self, action: #selector(downloadNowClicked))
                : linkButton("Choose…", target: self, action: #selector(setupClicked))
            now.setContentHuggingPriority(.required, for: .horizontal)
            now.setContentCompressionResistancePriority(.required, for: .horizontal)
            row.append(now)
        }
        let line = hstack(row, spacing: 12)
        line.distribution = .fill
        return line
    }

    @objc private func downloadNowClicked() { onDownloadNow() }

    /// When the reminder comes, for a sentence about it.
    static func reminderTime() -> String {
        let minutes = UserDefaults.standard.integer(forKey: "reminderMinutes")
        return minutes == 0 ? "when a class starts" : "\(minutes) minutes into a class"
    }

    // MARK: sidebar

    private func sidebarScroll() -> NSView {
        let col = NSTableColumn(identifier: .init("page"))
        sidebar.addTableColumn(col)
        sidebar.headerView = nil
        let menu = NSMenu()
        menu.delegate = self
        sidebar.menu = menu
        sidebar.floatsGroupRows = false
        sidebar.style = .sourceList
        sidebar.rowSizeStyle = .default
        sidebar.dataSource = self
        sidebar.delegate = self
        sidebar.backgroundColor = .clear
        sidebar.focusRingType = .none
        let scroll = NSScrollView()
        scroll.documentView = sidebar
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }

    /// Opens Settings. Under the list and not a row of it, so it stays in place while the classes scroll and is never selected.
    private lazy var settingsButton: NSButton = {
        let b = quietButton("", tip: "Open Settings (⌘,)")
        b.title = "Settings"
        b.font = .systemFont(ofSize: 13)
        b.alignment = .left
        b.contentTintColor = .labelColor
        // The symbol is centred in 20 pt with the gap after it, as in a row, so symbol and title line up with the list.
        if let symbol = quietSymbol(Page.general.symbol) {
            let image = NSImage(size: NSSize(width: 26, height: symbol.size.height), flipped: false) { _ in
                symbol.draw(in: NSRect(origin: NSPoint(x: (20 - symbol.size.width) / 2, y: 0), size: symbol.size))
                return true
            }
            image.isTemplate = true
            b.image = image
            b.imagePosition = .imageLeading
            b.imageHugsTitle = true
        }
        b.setAccessibilityLabel("Settings")
        b.target = self
        b.action = #selector(settingsClicked)
        return b
    }()

    @objc private func settingsClicked() { showSettings() }

    func numberOfRows(in tableView: NSTableView) -> Int { side.count }

    /// The classes with lectures or on the timetable, each with how many lectures it has. Rebuilt only when that changed.
    private func syncSidebar() {
        var counts: [String: Int] = [:]
        for x in lastStatus.lectures { counts[x.cls, default: 0] += 1 }
        let timetabled = classNames()
        ClassColours.assign(timetabled)
        let others = counts.keys.filter { !$0.isEmpty && !timetabled.contains($0) }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        var next: [Side] = [.page(.today), .page(.schedule), .page(.activity), .heading("Lectures"), .lectures(nil, lastStatus.lectures.count)]
        next += (timetabled + others).map { .lectures($0, counts[$0] ?? 0) }
        if let unsorted = counts[""] { next.append(.lectures("", unsorted)) }
        if next != side {
            side = next
            sideSync = true
            sidebar.reloadData()
            sideSync = false
            markSidebar()
        } else if let row = side.firstIndex(of: .page(.activity)) {
            // The spinner and the count of failures.
            if activitySign != activitySignShown {
                sidebar.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
            }
        }
    }

    /// Work going on, or how much failed.
    private var activitySign: String {
        let s = lastStatus
        if !s.failed.isEmpty { return "\(s.failed.count)" }
        return s.currentJob != nil || s.fastRunning || s.accurateRunning || accurateRunning() ? "busy" : ""
    }
    private var activitySignShown = ""

    /// The row for the page that is showing.
    private func markSidebar() {
        let row = side.firstIndex { item in
            switch item {
            case .page(let page): return page == current
            case .lectures(let cls, _): return current == .lectures && cls == recordings.classFilter
            case .heading: return false
            }
        }
        sideSync = true
        if let row { if sidebar.selectedRow != row { sidebar.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) } }
        else { sidebar.deselectAll(nil) }
        sideSync = false
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .heading = side[row] { return true } else { return false }
    }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .heading = side[row] { return false } else { return true }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = SideCell()
        var symbol: NSImage?, title = "", trailing: NSView?, tip: String?
        switch side[row] {
        case .heading(let text):
            let t = NSTextField(labelWithString: text)
            t.translatesAutoresizingMaskIntoConstraints = false
            cell.textField = t
            cell.addSubview(t)
            NSLayoutConstraint.activate([t.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4), t.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
            return cell
        case .page(let page):
            title = page.title
            symbol = NSImage(systemSymbolName: page.symbol, accessibilityDescription: nil)
            if page == .activity {
                activitySignShown = activitySign
                if activitySign == "busy" {
                    let wheel = NSProgressIndicator()
                    wheel.style = .spinning
                    wheel.controlSize = .small
                    wheel.startAnimation(nil)
                    wheel.setAccessibilityLabel("Working")
                    trailing = wheel
                    tip = "A transcript is being written"
                } else if !activitySign.isEmpty {
                    let count = label(activitySign, size: 11, weight: .semibold, color: textShade(light: 0xB45309, dark: 0xFFB45C))
                    count.setAccessibilityLabel("\(activitySign) failed")
                    trailing = count
                    cell.alert = count
                    tip = activitySign == "1" ? "1 recording failed" : "\(activitySign) recordings failed"
                }
            }
        case .lectures(let cls, let count):
            title = cls.map { $0.isEmpty ? "Unsorted" : $0 } ?? "All Lectures"
            if let cls { cell.selectedImage = classMark(cls, size: 10, white: true) }
            symbol = cls.map { classMark($0, size: 10) } ?? NSImage(systemSymbolName: Page.lectures.symbol, accessibilityDescription: nil)
            if count > 0 {
                let n = label("\(count)", size: 11, color: .secondaryLabelColor)
                n.setAccessibilityLabel(count == 1 ? "1 lecture" : "\(count) lectures")
                trailing = n
            }
            tip = title
        }
        let image = NSImageView(image: symbol ?? NSImage())
        image.symbolConfiguration = .init(pointSize: 14, weight: .regular)
        cell.plainImage = image.image
        let text = NSTextField(labelWithString: title)
        text.font = .systemFont(ofSize: 13)
        text.lineBreakMode = .byTruncatingTail
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cell.imageView = image
        cell.textField = text
        cell.toolTip = tip
        let line = hstack([image, text, spacer()] + (trailing.map { [$0] } ?? []), spacing: 8)
        line.distribution = .fill
        trailing?.setContentCompressionResistancePriority(.required, for: .horizontal)
        trailing?.setContentHuggingPriority(.required, for: .horizontal)
        line.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(line)
        NSLayoutConstraint.activate([
            image.widthAnchor.constraint(equalToConstant: 20),
            line.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            line.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            line.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !sideSync, side.indices.contains(sidebar.selectedRow) else { return }
        switch side[sidebar.selectedRow] {
        case .page(let page): select(page)
        case .lectures(let cls, _): showLectures(cls)
        case .heading: break
        }
    }

    /// Right-click a class: record it, its words, its colour, its icon.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu === recordItem?.menu { fillRecordMenu(menu); return }
        guard side.indices.contains(sidebar.clickedRow), case .lectures(let cls?, _) = side[sidebar.clickedRow], !cls.isEmpty else { return }
        fillClassMenu(menu, cls)
    }

    private func fillClassMenu(_ menu: NSMenu, _ cls: String) {
        func item(_ title: String, _ action: Selector, _ value: Any, in m: NSMenu) -> NSMenuItem {
            let i = m.addItem(withTitle: title, action: action, keyEquivalent: "")
            i.target = self
            i.representedObject = value
            return i
        }
        let recording = !live().recording.isEmpty
        item("Record \(cls)", #selector(recordNamed(_:)), cls, in: menu).isEnabled = !recording
        menu.autoenablesItems = false
        _ = item("Word List", #selector(openWords(_:)), cls, in: menu)
        if lastStatus.lectures.contains(where: { $0.cls == cls }) { _ = item("Hand Over Lectures…", #selector(handOverClass(_:)), cls, in: menu) }
        menu.addItem(.separator())
        let colours = NSMenu()
        for (i, colour) in ClassColours.palette.enumerated() {
            let entry = item(colour.name, #selector(pickColour(_:)), [cls, String(i)], in: colours)
            entry.image = symbolMark(nil, colour.color, dot: 12, roomy: false)
            entry.keepImage()
            entry.state = ClassColours.index(cls) == i ? .on : .off
        }
        let holder = NSMenuItem(title: "Colour", action: nil, keyEquivalent: "")
        holder.submenu = colours
        menu.addItem(holder)
        let icons = NSMenu()
        func add(_ name: String, _ symbol: String?) {
            let entry = item(name, #selector(pickIcon(_:)), [cls, symbol ?? ""], in: icons)
            entry.image = symbolMark(symbol, ClassColours.color(cls), dot: 10, roomy: true)
            entry.keepImage()
            entry.state = ClassIcons.symbol(cls) == symbol ? .on : .off
        }
        add("Dot", nil)
        for group in ClassIcons.groups {
            icons.addItem(.separator())
            for icon in group { add(icon.name, icon.symbol) }
        }
        let iconHolder = NSMenuItem(title: "Icon", action: nil, keyEquivalent: "")
        iconHolder.submenu = icons
        menu.addItem(iconHolder)
    }

    /// Transcripts of a class in a file for a study tool (hand_over.swift): of this class, or of the one that is open.
    private var handOverWindow: HandOverWindow?
    func handOver(_ cls: String? = nil, only: PipelineStatus.Lecture? = nil) {
        let made = handOverWindow ?? HandOverWindow()
        if handOverWindow == nil {
            handOverWindow = made
            watchSight(of: made.window)
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: made.window, queue: .main) { [weak self] _ in
                guard let self, !self.window.isVisible, !self.window.isMiniaturized, self.settingsMade?.window.isVisible != true else { return }
                self.timer?.invalidate(); self.timer = nil
            }
        }
        made.show(lastStatus.lectures.isEmpty ? readPipelineStatus() : lastStatus, cls: cls ?? recordings.classFilter ?? recordings.openClass, only: only)
    }
    @objc private func handOverClass(_ sender: NSMenuItem) { handOver(sender.representedObject as? String) }
    @objc private func handOverClicked() { handOver() }

    @objc private func recordNamed(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        onRecord(name)
        DispatchQueue.main.async { self.updateLive() }
    }
    @objc private func openWords(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        let file = classVocabURL(name)
        if FileManager.default.fileExists(atPath: file.path) { NSWorkspace.shared.open(file) } else { showSettings(.dictionary) }
    }
    @objc private func pickColour(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], let i = Int(pair[1]) else { return }
        ClassColours.set(pair[0], i)
        redrawMarks()
        fillVisiblePage()
    }
    @objc private func pickIcon(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String] else { return }
        ClassIcons.set(pair[0], pair[1].isEmpty ? nil : pair[1])
        redrawMarks()
        fillVisiblePage()
    }
    /// A class got another colour or icon.
    private func redrawMarks() {
        side = []   // the dots and icons are pictures, made with the row
        syncSidebar()
        today.reset()
        scheduleShown = nil
        recordings.recolour()
    }
    /// The account brought settings from another Mac, and a colour or an icon can be among them. No refresh looks for those.
    private func settingsCame() {
        redrawMarks()
        if window.isVisible { fillVisiblePage() }   // one that is closed or in the Dock is filled when it is back
    }

    /// Shows a page (the sidebar, ⌘1…⌘4). A pane of Settings opens in its own window.
    func select(_ page: Page) {
        if page.inSettings { settingsWindow.select(page); return }
        let changed = page != current || detail.view.subviews.isEmpty
        if page != .lectures, current == .lectures { clearSearch() }
        current = page
        if changed {
            let pane: NSView = page == .lectures ? recordings : pages[page]!.scroll
            detail.view.subviews.forEach { $0.removeFromSuperview() }
            pane.translatesAutoresizingMaskIntoConstraints = false
            detail.view.addSubview(pane)
            // Lectures is a plain view, not a scroll view that insets itself, so keep it below the title bar.
            let top = page == .lectures ? detail.view.safeAreaLayoutGuide.topAnchor : detail.view.topAnchor
            NSLayoutConstraint.activate([
                pane.topAnchor.constraint(equalTo: top),
                pane.leadingAnchor.constraint(equalTo: detail.view.leadingAnchor),
                pane.trailingAnchor.constraint(equalTo: detail.view.trailingAnchor),
                pane.bottomAnchor.constraint(equalTo: detail.view.bottomAnchor),
            ])
        }
        fillVisiblePage()
        markSidebar()
        syncTitle()
        // Today has the button on the page itself, larger and with the class it is for.
        if #available(macOS 15, *) {
            recordItem?.isHidden = page == .today
            handOverItem?.isHidden = page != .lectures
        }
    }

    /// The lectures of one class, or all of them.
    func showLectures(_ cls: String?) {
        recordings.setClass(cls)
        select(.lectures)
    }

    /// The page's name, and under it what is on it.
    private func syncTitle() {
        switch current {
        case .lectures:
            let cls = recordings.classFilter
            window.title = cls.map { $0.isEmpty ? "Unsorted" : $0 } ?? "All Lectures"
            let here = lastStatus.lectures.filter { cls == nil || $0.cls == cls }
            let seconds = here.compactMap(\.seconds).reduce(0, +)
            window.subtitle = here.isEmpty ? "" : (here.count == 1 ? "1 lecture" : "\(here.count) lectures") + (seconds > 0 ? ", \(lengthLabel(seconds))" : "")
        case .today:
            window.title = "Today"
            window.subtitle = stamp(Date(), "EEEE, MMMM d")
        default:
            window.title = current.title
            window.subtitle = ""
        }
    }

    // MARK: toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, Self.handOverID, Self.searchID, Self.recordID]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case Self.searchID:
            let item = NSSearchToolbarItem(itemIdentifier: id)
            item.label = "Search"
            item.searchField.placeholderString = "Search lectures"
            item.searchField.delegate = self
            item.searchField.sendsSearchStringImmediately = false
            item.preferredWidthForSearchField = 220
            item.searchField.widthAnchor.constraint(lessThanOrEqualToConstant: 240).isActive = true
            searchItem = item
            return item
        case Self.handOverID:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Hand Over Lectures"
            item.toolTip = "Hand over lectures to a study tool"
            item.image = NSImage(systemSymbolName: "square.and.arrow.up.on.square", accessibilityDescription: item.label)
            item.isBordered = true
            item.target = self
            item.action = #selector(handOverClicked)
            item.visibilityPriority = .low
            handOverItem = item
            if #available(macOS 15, *) { item.isHidden = current != .lectures }
            return item
        case Self.recordID:
            let item = NSMenuToolbarItem(itemIdentifier: id)
            item.isBordered = true
            item.target = self
            item.action = #selector(recordClicked)
            let menu = NSMenu()
            menu.delegate = self
            menu.autoenablesItems = false
            item.menu = menu
            if #available(macOS 26, *) { item.style = .prominent; item.backgroundTintColor = .systemRed }
            recordItem = item
            recordShown = nil
            updateRecordItem()
            if #available(macOS 15, *) { item.isHidden = current == .today }
            return item
        default: return nil
        }
    }

    /// Record, or the time and Stop while something records. It is on every page.
    private func updateRecordItem() {
        guard let item = recordItem else { return }
        let recording = !live().recording.isEmpty
        let title = recording ? clockStamp(liveClass().seconds) : "Record"
        guard title != recordShown else { return }
        recordShown = title
        item.title = title
        let label = recording ? "Stop" : "Record"
        guard item.label != label else { return }   // only the time went on, and a new picture every second lays out the whole toolbar
        item.label = label
        item.toolTip = recording ? "Stop and save the recording" : "Record the class that is on"
        item.image = NSImage(systemSymbolName: recording ? "stop.fill" : "record.circle", accessibilityDescription: item.label)
    }

    private func fillRecordMenu(_ menu: NSMenu) {
        func add(_ title: String, _ action: Selector, _ value: String? = nil) {
            let i = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            i.target = self
            i.representedObject = value
            if let value, action == #selector(recordNamed(_:)) {
                i.image = classMark(value)
                i.keepImage()
            }
        }
        if !live().recording.isEmpty {
            for mark in ["didn't follow", "this matters", "deadline"] { add("Mark: \(markTitle(mark))", #selector(markFromMenu(_:)), mark) }
            menu.addItem(.separator())
            add("Add Slides…", #selector(addSlidesClicked))
            add("Stop & Save", #selector(recordClicked))
            return
        }
        for name in classNames() { add(name, #selector(recordNamed(_:)), name) }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        add("One-off Recording", #selector(recordOneOff))
        add("Record System Audio", #selector(recordSystem))
    }

    /// Until when a click on Record or Stop counts for nothing. One turns into the other, so the second click of a double click must do nothing.
    private var recordWaits = Date.distantPast
    var justPressedRecord: Bool { Date() < recordWaits }
    /// Called when the start or the stop is done. Either can take a moment, and a second click waits for it. After Stop only as
    /// long as a double click can take: the next lecture may be starting.
    func notePressedRecord(stop: Bool = false) { recordWaits = Date().addingTimeInterval(stop ? NSEvent.doubleClickInterval : 1) }

    @objc private func recordClicked() {
        guard !justPressedRecord else { return }
        let stops = !live().recording.isEmpty
        if stops { onStop() } else { onRecord(nil) }
        notePressedRecord(stop: stops)
        DispatchQueue.main.async { self.updateLive() }
    }
    @objc private func recordOneOff() { onRecordEvent(false); DispatchQueue.main.async { self.updateLive() } }
    @objc private func recordSystem() { onRecordSystem(nil); DispatchQueue.main.async { self.updateLive() } }
    @objc private func markFromMenu(_ sender: NSMenuItem) { if let mark = sender.representedObject as? String { onMark(mark) } }
    /// The button of an empty class page: the class it is about.
    private func recordHere() {
        guard live().recording.isEmpty else { select(.today); return }   // what is being recorded is there
        onRecord(recordings.classFilter.flatMap { $0.isEmpty ? nil : $0 })
        DispatchQueue.main.async { self.updateLive() }
    }

    // MARK: search

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSearchField, field === searchItem?.searchField else { return }
        search(field.stringValue)
    }

    /// The clear button tells only this when the field is not being edited.
    func searchFieldDidEndSearching(_ field: NSSearchField) { search(field.stringValue) }

    /// Typing goes to the lectures, whatever page is up: the class that is open, or all of them.
    private func search(_ text: String) {
        if current != .lectures {
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            recordings.setClass(nil)
            select(.lectures)
        }
        recordings.setQuery(text)
    }

    private func clearSearch() {
        searchItem?.searchField.stringValue = ""
        recordings.setQuery("")
    }

    /// Edit > Find: the search field.
    func focusSearch() {
        if window.isVisible { window.makeKeyAndOrderFront(nil) } else { show() }   // Settings can be in front
        searchItem?.beginSearchInteraction()
    }

    // MARK: classes of the timetable

    func slots(on day: Date) -> [ClassSlot] {
        timetable().filter { Calendar.current.isDate($0.start, inSameDayAs: day) }.sorted { $0.start < $1.start }
    }

    /// The lecture behind a transcript the scan found. Their paths can start differently, so only folder and name are compared.
    private func lecture(at json: URL) -> PipelineStatus.Lecture? {
        func short(_ url: URL) -> String { url.pathComponents.suffix(2).joined(separator: "/") }
        let kept = keptLectures ?? Dictionary(lastStatus.lectures.map { (short($0.json), $0) }, uniquingKeysWith: { a, _ in a })
        keptLectures = kept
        return kept[short(json)]
    }

    func state(of slot: ClassSlot) -> SlotState {
        let now = Date(), key = slot.key
        if !live().recording.isEmpty, let on = recordingSlot(), on.key == key { return .recording }
        if slot.start > now { return .upcoming }
        if savingSlots().contains(key) { return .recorded(nil) }
        if let json = scan.transcripts[key] { return lecture(at: json).map { .recorded($0) } ?? .unknown }
        if let file = scan.failed[key], !savedSlots.contains(key) { return .failed(file) }
        if scan.recorded.contains(key) || savedSlots.contains(key) { return .recorded(nil) }
        if !slotEnded(slot, now: now) { return .onNow }
        guard scan.looked.contains(key) else { return .unknown }
        return scan.missed.contains { $0.key == key } ? .missed : .past
    }

    /// The app saved the recording of this class. The next scan finds the file.
    func recordingSaved(_ slot: ClassSlot?) {
        if let slot { savedSlots.insert(slot.key) }
    }
    /// The app started a recording, from here or from the menu bar.
    func recordingStarted() { today.console.forgetChoices() }

    // MARK: while recording

    /// Open a lecture on the Lectures page.
    func openLecture(_ json: URL) {
        clearSearch()
        recordings.reload(lastStatus.lectures)
        recordings.openLecture(json)
        select(.lectures)
    }

    /// The parts that change every second while recording: the console on Today, and the toolbar's button.
    func updateLive() {
        updateRecordItem()
        if current == .today { today.fill(lastStatus) }
        if current == .activity { activity.tick(lastStatus) }
        if current == .schedule { weekView?.placeNow() }
    }

    @objc private func addSlidesClicked() { onAddSlides(); DispatchQueue.main.async { self.updateLive() } }
    @objc func runAccurateClicked() { onRunAccurate(); DispatchQueue.main.async { self.fillVisiblePage() } }
    /// For a recording in Failed, by the name of its file.
    func retryButton(_ file: String) -> NSButton {
        let button = glassButton("Try again", target: self, action: #selector(retryClicked(_:)))
        button.identifier = .init(file)
        button.toolTip = "Put it back in the Inbox"
        return button
    }
    @objc private func retryClicked(_ sender: NSButton) {
        slotPopover?.close()
        guard let name = sender.identifier?.rawValue else { return }
        if let problem = retryFailed(meetingsDir.appendingPathComponent("Failed").appendingPathComponent(name)) {
            let alert = NSAlert()
            alert.messageText = "Could not try \(name) again"
            alert.informativeText = problem
            alert.runModal()
        } else { sender.isEnabled = false }
        refresh()
    }
    @objc func transcriptsClicked() { onOpenTranscripts() }
    @objc func inboxClicked() { onOpenInbox() }
    @objc func logClicked() { onOpenLog() }
    @objc func openSchedule() { select(.schedule) }
    @objc func openActivity() { select(.activity) }

    /// A recording or a timetable, picked instead of dropped.
    @objc func chooseFile() {
        let panel = NSOpenPanel()
        panel.message = "A recording to transcribe, or a photo, PDF or calendar file with your timetable."
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        panel.urls.forEach { onFile($0) }
    }

    /// Month calendar of missed classes, plus the selected day's rows. Nil when nothing is missed.
    private func missedSection(footnote: String) -> (card: CardView, footnote: NSView)? {
        let missed = missedList
        guard !missed.isEmpty else { return nil }
        let cal = localCalendar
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
        let calendar = vstack([missedMonthHeader(month: month, earliest: earliest, current: current, count: monthMissed.count),
                               missedMonthGrid(month: month, missed: monthMissed, now: now)], spacing: 8)
        for part in calendar.arrangedSubviews { part.widthAnchor.constraint(equalTo: calendar.widthAnchor).isActive = true }
        card.add(calendar, vertical: 10)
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

    private func missedMonthHeader(month: Date, earliest: Date, current: Date, count: Int) -> NSView {
        let prev = iconButton("chevron.left", tip: "Previous month", target: self, action: #selector(missedPrevMonth))
        prev.isEnabled = month > earliest
        let next = iconButton("chevron.right", tip: "Next month", target: self, action: #selector(missedNextMonth))
        next.isEnabled = month < current
        return hstack([label(missedMonthTitle(month), weight: .semibold), spacer(),
                       valueLabel(count == 0 ? "None missed" : "\(count) missed"), prev, next], spacing: 8)
    }

    private func missedMonthGrid(month: Date, missed: [ClassSlot], now: Date) -> NSView {
        let cal = localCalendar
        let missedDays = Set(missed.map { cal.startOfDay(for: $0.start) })
        let first = startOfMonth(month)
        let dayCount = cal.range(of: .day, in: .month, for: first)?.count ?? 30
        let lead = (cal.component(.weekday, from: first) - cal.firstWeekday + 7) % 7
        let symbols = cal.veryShortWeekdaySymbols
        func weekRow(_ cells: [NSView]) -> NSView {
            let row = hstack(cells, spacing: 0)
            row.distribution = .fillEqually
            return row
        }
        var weeks: [NSView] = [weekRow((0..<7).map { i in
            let t = label(symbols[(i + cal.firstWeekday - 1) % 7], size: 11, weight: .medium, color: .secondaryLabelColor)
            t.alignment = .center
            return t
        })]
        // One blank view per weekday before the 1st. A single view repeated would fill only one column.
        var cells: [NSView] = (0..<lead).map { _ in NSView() }
        for day in 1...dayCount {
            guard let date = cal.date(byAdding: .day, value: day - 1, to: first) else { continue }
            let selected = missedDay.map { cal.isDate($0, inSameDayAs: date) } ?? false
            let button = MonthDayButton(day: day, missed: missedDays.contains(cal.startOfDay(for: date)),
                                        today: cal.isDateInToday(date), selected: selected,
                                        target: self, action: #selector(missedDayClicked(_:)))
            button.identifier = .init(stamp(date, "yyyy-MM-dd"))
            button.setAccessibilityLabel(stamp(date, "EEEE MMMM d") + (button.missed ? ", missed" : "")
                                         + (cal.isDateInToday(date) ? ", today" : "") + (selected ? ", selected" : ""))
            button.isEnabled = date <= now
            cells.append(button)
        }
        while cells.count % 7 != 0 { cells.append(NSView()) }
        for i in stride(from: 0, to: cells.count, by: 7) { weeks.append(weekRow(Array(cells[i..<(i + 7)]))) }
        let grid = vstack(weeks, spacing: 0)
        for week in weeks { week.widthAnchor.constraint(equalTo: grid.widthAnchor).isActive = true }
        return grid
    }

    @objc private func missedPrevMonth() {
        let month = missedMonth ?? startOfMonth(Date())
        missedMonth = localCalendar.date(byAdding: .month, value: -1, to: month)
        missedDay = nil
        refillMissedPages()
    }

    @objc private func missedNextMonth() {
        let month = missedMonth ?? startOfMonth(Date())
        missedMonth = localCalendar.date(byAdding: .month, value: 1, to: month)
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

    private func refillMissedPages() { fillSchedule() }

    /// One missed class: the name, when it was, and a way to add a recording. Dropping a file on the row does the same.
    private func missedRow(_ slot: ClassSlot) -> NSView {
        let add = glassButton("Add recording…", target: self, action: #selector(addMissedClicked(_:)))
        add.identifier = .init(slot.key)
        let title = label(slotName(slot), weight: .medium)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)   // a long name shortens and the page keeps its width
        let words = textColumn([title, wrappingLabel("\(slotLine(slot)) · No recording", size: 11, color: .secondaryLabelColor)])
        add.setContentHuggingPriority(.required, for: .horizontal)
        add.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = hstack([ClassBar(slot.className.isEmpty ? slot.course : slot.className), words, add], spacing: 12)
        row.distribution = .fill
        return dropRow(row, for: slot)
    }

    /// A row that takes a recording for this class.
    func dropRow(_ row: NSView, for slot: ClassSlot) -> NSView {
        let drop = ClassDrop("Drop to add it to \(slotName(slot)), \(stamp(slot.start, "EEE MMM d HH:mm"))")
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

    @objc func addMissedClicked(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue,
              let slot = missedList.first(where: { $0.key == key }) else { return }
        onAddMissedRecording(slot)
    }

    // MARK: lectures

    private func fillLectures(_ s: PipelineStatus) { recordings.reload(s.lectures) }

    // MARK: schedule

    private func fillSchedule() {
        // Filling again would take the class away from under its popover.
        if slotPopover?.isShown == true { scheduleWaits = true; return }
        let page = pages[.schedule]!
        let upcoming = upcomingSlots()
        let names = classNames()
        let all = timetable()
        var now = ScheduleShown(all: all, upcoming: upcoming, missed: missedList, names: names, states: slotsOfWeek(all).map { state(of: $0).key },
                                week: weekShown, month: missedMonth, day: missedDay, today: localCalendar.startOfDay(for: Date()), listOpen: classListOpen,
                                texts: [scheduleSummary(), StatusWindow.reminderTime()],
                                flags: [hasUpload(), scheduleCleared(), scheduleIsNew(), calendarRefused()])
        guard now != scheduleShown else { weekView?.placeNow(); return }
        defer {   // building it settles on a week, a month and a day
            (now.week, now.month, now.day) = (weekShown, missedMonth, missedDay)
            scheduleShown = now
        }
        page.clear()
        weekView = nil
        if all.isEmpty, !hasUpload(), missedList.isEmpty {
            // Nothing to show, so only how to add one.
            let empty = CardView()
            let none = scheduleCleared(), cleared = none && !scheduleIsNew(), refused = calendarRefused()
            empty.add(formRow(cleared ? "The timetable is cleared" : refused ? Self.calendarClosed.title : none || names.isEmpty ? "No timetable yet" : "No classes in the next 14 days",
                              subtitle: cleared ? "Lectern does not read the calendar until you turn it back on, or add a timetable."
                                  : refused ? Self.calendarClosed.about
                                  : none ? "With a timetable, recordings are named after your classes, and Lectern asks to record \(StatusWindow.reminderTime())."
                                  : "Lectern reads the calendar. An event counts when its title is a class with a word list, like Calc or MATH101.",
                              icon: IconTile("calendar.badge.plus", color: .systemBlue),
                              accessory: none ? glassButton("Use calendar", target: self, action: #selector(calendarClicked))
                                  : refused ? glassButton("Open System Settings", target: self, action: #selector(calendarSettingsClicked)) : nil),
                      separatorInset: 48, minHeight: 52)
            empty.add(importButtons(), separatorInset: 48, vertical: 10)
            page.add(empty, after: 6)
            page.note("Or drop a photo, PDF, or calendar file on this window. Labs, tutorials and seminars are left out.")
            if !names.isEmpty { addClassList(to: page, names, upcoming) }
            return
        }
        if !all.isEmpty {
            page.add(weekHeader(all), after: 8)
            let card = CardView()
            card.add(week(all), vertical: 0, horizontal: 4)
            page.add(card, after: 22)
        }

        if let missed = missedSection(footnote: "This month and last month. A recording still in the Inbox, or one that failed, still counts.") {
            page.section("Missed", missed.card, footnote: missed.footnote)
            let views = page.column.arrangedSubviews
            missedTitle = views.firstIndex(of: missed.card).flatMap { $0 > 0 ? views[$0 - 1] : nil }
        }

        addClassList(to: page, names, upcoming)

        let card = CardView()
        var sourceButtons: [NSView] = []
        if hasUpload() || scheduleCleared() {
            sourceButtons.append(glassButton("Use calendar", target: self, action: #selector(calendarClicked)))
        } else if calendarRefused() {
            sourceButtons.append(glassButton("Open System Settings", target: self, action: #selector(calendarSettingsClicked)))
        }
        if !scheduleCleared() {
            sourceButtons.append(glassButton("Clear schedule", role: .remove, target: self, action: #selector(clearClicked)))
        }
        card.add(formRow("Class times from", subtitle: scheduleSummary(), icon: IconTile("calendar", color: .systemRed),
                         accessory: sourceButtons.isEmpty ? nil : hstack(sourceButtons)), separatorInset: 48, minHeight: 48)
        if hasUpload() {
            card.add(formRow("Lecture schedule",
                             subtitle: "Corrections, and the start and end of classes.",
                             icon: IconTile("calendar.badge.clock", color: .systemRed),
                             accessory: glassButton("Show", target: self, action: #selector(showScheduleClicked))),
                     separatorInset: 48, minHeight: 48)
        }
        card.add(importButtons(), separatorInset: 14, vertical: 10)
        page.section("Timetable", card, footnote: wrappingLabel(
            "Or drop a photo, PDF, or calendar file on this window. Labs, tutorials and seminars are left out. You can set the start and end of classes when you import.",
            size: 11, color: .secondaryLabelColor))
    }

    /// Schedule, scrolled down to this month's missed classes. The week above them can fill the whole window.
    func showMissed() {
        missedMonth = startOfMonth(Date())
        missedDay = nil
        select(.schedule)
        window.contentView?.layoutSubtreeIfNeeded()
        guard let title = missedTitle, let scroll = pages[.schedule]?.scroll, let doc = scroll.documentView, title.isDescendant(of: doc) else { return }
        let clip = scroll.contentView
        var to = clip.bounds
        to.origin.y = title.convert(title.bounds, to: doc).minY - scroll.contentInsets.top - 12
        clip.scroll(to: clip.constrainBoundsRect(to).origin)
        scroll.reflectScrolledClipView(clip)
    }

    private func importButtons() -> NSView {
        let buttons = FlowView(spacing: 8)
        buttons.add(glassButton("Upload schedule…", symbol: "arrow.up.doc", target: self, action: #selector(uploadClicked)))
        buttons.add(glassButton("Paste schedule", symbol: "doc.on.clipboard", target: self, action: #selector(pasteClicked)))
        buttons.add(glassButton("Google Calendar…", symbol: "calendar.badge.plus", target: self, action: #selector(googleClicked)))
        return buttons
    }

    /// Each class with its weekly times and rooms.
    private func addClassList(to page: PageView, _ names: [String], _ upcoming: [ClassSlot]) {
        let classes = CardView()
        if names.isEmpty {
            classes.add(formRow("No classes on the calendar yet",
                                subtitle: "Classes appear here when the calendar or an uploaded schedule has them.",
                                icon: IconTile("list.bullet", color: .systemBlue)), separatorInset: 48)
        }
        for name in names {
            let times = classTimes(name, in: upcoming)
            let title = label(name, weight: .medium)
            title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)   // a long name shortens and the page keeps its width
            let words = [title] + (times.isEmpty ? [] : [wrappingLabel(times, size: 11, color: .secondaryLabelColor)])
            let row = hstack([ClassBar(name, height: 26), textColumn(words)], spacing: 12)
            row.distribution = .fill
            classes.add(row, separatorInset: 30)
        }
        page.add(classListHeader(), after: classListOpen ? 6 : 22)
        if classListOpen { page.add(classes, after: 22) }
    }

    /// "December 21 – 25" with the way to the weeks around it. The timetable is known from last month to two weeks ahead.
    private func weekHeader(_ all: [ClassSlot]) -> NSView {
        let cal = localCalendar
        let this = startOfWeek(Date())
        let first = startOfWeek(max(all.first?.start ?? this, missedLookbackStart(Date())))
        let last = startOfWeek(max(all.last?.start ?? this, Date()))
        let week = min(max(weekShown ?? this, min(first, this)), last)
        weekShown = week == this ? nil : week
        let days = WeekView.days(of: week, with: all)
        let from = days.first ?? week, to = days.last ?? week
        let title = stamp(from, "MMMM d") + " – " + stamp(to, cal.isDate(from, equalTo: to, toGranularity: .month) ? "d" : "MMMM d")
        let prev = iconButton("chevron.left", tip: "Previous week", target: self, action: #selector(previousWeek))
        prev.isEnabled = week > first
        let next = iconButton("chevron.right", tip: "Next week", target: self, action: #selector(nextWeek))
        next.isEnabled = week < last
        let now = glassButton("This week", target: self, action: #selector(thisWeek))
        now.isHidden = week == this
        let row = hstack([label(title, size: 17, weight: .semibold), spacer(), now, prev, next], spacing: 8)
        row.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 0)
        return row
    }

    /// The classes of the week that shows.
    private func slotsOfWeek(_ all: [ClassSlot]) -> [ClassSlot] {
        let week = weekShown ?? startOfWeek(Date())
        return all.filter { localCalendar.isDate($0.start, equalTo: week, toGranularity: .weekOfYear) }
    }

    private func week(_ all: [ClassSlot]) -> NSView {
        let week = weekShown ?? startOfWeek(Date())
        let view = WeekView(week: week, slots: slotsOfWeek(all).map { ($0, state(of: $0)) }) { [weak self] block, state in self?.openSlot(block, state) }
        weekView = view
        return view
    }

    @objc private func previousWeek() { moveWeek(-1) }
    @objc private func nextWeek() { moveWeek(1) }
    @objc private func thisWeek() { weekShown = nil; fillSchedule() }
    private func moveWeek(_ step: Int) {
        weekShown = localCalendar.date(byAdding: .weekOfYear, value: step, to: weekShown ?? startOfWeek(Date()))
        fillSchedule()
    }

    /// A class in the week: its transcript when there is one, otherwise what is known and what can be done.
    private func openSlot(_ block: SlotBlock, _ state: SlotState) {
        if case .recorded(let lecture?) = state { openLecture(lecture.json); return }
        let slot = block.slot
        var parts: [NSView] = [label(slotName(slot), size: 14, weight: .semibold),
                               label(slotLine(slot), size: 12, color: .secondaryLabelColor)]
        if !block.words.isEmpty { parts.append(label(block.words, size: 12, color: .secondaryLabelColor)) }
        var button: NSButton?
        switch state {
        case .missed, .past:
            button = glassButton("Add recording…", target: self, action: #selector(addSlotRecording(_:)))
        case .onNow where live().recording.isEmpty && !slot.className.isEmpty:
            button = glassButton("Record", symbol: "record.circle", role: .record, target: self, action: #selector(recordSlot(_:)))
        case .failed(let file):
            if let reason = lastStatus.failed.first(where: { $0.file.lastPathComponent == file })?.reason, !reason.isEmpty {
                let why = wrappingLabel(reason, size: 12, color: .secondaryLabelColor)
                why.widthAnchor.constraint(lessThanOrEqualToConstant: 280).isActive = true
                parts.append(why)
            }
            button = retryButton(file)
        default: break
        }
        if let button {
            if button.identifier == nil { button.identifier = .init(slot.key) }
            parts.append(button)
        }
        let stack = vstack(parts, spacing: 6)
        if parts.count > 2, let button { stack.setCustomSpacing(12, after: parts[parts.count - 2]); _ = button }
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        let controller = NSViewController()
        controller.view = stack
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.delegate = self
        popover.show(relativeTo: block.bounds, of: block, preferredEdge: .maxX)
        slotPopover = popover
    }
    @objc private func addSlotRecording(_ sender: NSButton) {
        slotPopover?.close()
        if let slot = timetable().first(where: { $0.key == sender.identifier?.rawValue }) { onAddMissedRecording(slot) }
    }
    @objc private func recordSlot(_ sender: NSButton) {
        slotPopover?.close()
        if let slot = timetable().first(where: { $0.key == sender.identifier?.rawValue }) { onRecord(slot.className) }
        DispatchQueue.main.async { self.updateLive(); self.fillVisiblePage() }
    }

    /// A class's code, weekly times and rooms, from the next 14 days: "MATH101 · Mon, Wed 10:00 · Hall 1130". Empty when none are known.
    private func classTimes(_ name: String, in upcoming: [ClassSlot]) -> String {
        let slots = upcoming.filter { slotName($0) == name }
        func unique(_ values: [String]) -> [String] {
            var seen: Set<String> = []
            return values.filter { !$0.isEmpty && seen.insert($0).inserted }
        }
        let cal = Calendar.current
        let weekly = slots.sorted {
            let a = (cal.component(.weekday, from: $0.start) - cal.firstWeekday + 7) % 7
            let b = (cal.component(.weekday, from: $1.start) - cal.firstWeekday + 7) % 7
            return a == b ? stamp($0.start, "HH:mm") < stamp($1.start, "HH:mm") : a < b
        }
        let times = unique(weekly.map { stamp($0.start, "HH:mm") }).map { time in
            unique(weekly.filter { stamp($0.start, "HH:mm") == time }.map { stamp($0.start, "EEE") }).joined(separator: ", ") + " " + time
        }
        return [unique(slots.filter { !$0.isEvent }.map(\.course)).first ?? "", times.joined(separator: "; "),
                unique(slots.map(\.room)).joined(separator: ", ")].filter { !$0.isEmpty }.joined(separator: " · ")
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
        b.contentTintColor = .labelColor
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
    @objc private func calendarSettingsClicked() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
    }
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
        phoneCard.fill()   // only itself, so it is up to date all the same
        if !canvasBusy, canvasURLField.currentEditor() != nil || canvasTokenField.currentEditor() != nil { return }
        let page = pages[.integrations]!
        page.clear()
        fillTransfer(page)
        page.add(phoneCard.view, after: 22)
        fillCanvas(page)
    }

    /// The link to the iPhone and iPad has something new to say. The rest of the page stays as it is.
    func phoneLinkChanged() { phoneCard.fill() }

    private func buildTransferFields() {
        transferSourcePopup.removeAllItems()
        for source in transferSources {
            transferSourcePopup.addItem(withTitle: source.label)
            transferSourcePopup.lastItem?.representedObject = source.id
        }
        transferSourcePopup.target = self
        transferSourcePopup.action = #selector(transferSourceChanged)
        glassify(transferSourcePopup)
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
                ? "Lectern still transcribes the audio. The original text is kept beside our transcript."
                : transferNote,
            size: 12, color: transferNote.lowercased().contains("could not") || transferNote.lowercased().contains("missing")
                ? .systemOrange : .secondaryLabelColor))

        page.add(DropZone("Drop an export here",
                          hint: "Otter, Descript, Zoom, Teams, and the other apps. A plain recording can go anywhere on the main window.") { [weak self] url in
            self?.acceptTransferDrop(url)
        }, after: 22)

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
            let given = plan.given
            for (i, lec) in plan.lectures.enumerated() where !lec.textOnly || !given.contains(transferFile(lec.transcriptPath)) {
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
                let choices = plan.choices(for: lec)
                if !lec.textOnly, !choices.isEmpty || !lec.transcript.isEmpty {
                    let pair = NSPopUpButton()
                    pair.addItem(withTitle: lec.transcript.isEmpty ? "Pair transcript…" : lec.transcript)
                    for item in choices + (lec.transcript.isEmpty ? [] : [(name: "No transcript", path: "")]) {
                        let entry = NSMenuItem(title: item.name, action: nil, keyEquivalent: "")
                        entry.representedObject = item.path
                        pair.menu?.addItem(entry)
                    }
                    pair.identifier = NSUserInterfaceItemIdentifier(String(i))
                    pair.target = self
                    pair.action = #selector(transferPairClicked(_:))
                    pair.isEnabled = !transferBusy
                    glassify(pair)
                    accessory = hstack([pair, skip], spacing: 8)
                }
                preview.add(formRow(lec.title, subtitle: bits.joined(separator: " · "),
                                    icon: IconTile(lec.textOnly ? "doc.text" : "waveform", color: lec.skip ? .systemGray : .systemTeal),
                                    accessory: accessory),
                            separatorInset: 48)
            }
            for item in plan.unmatched where !given.contains(transferFile(item.path)) {
                preview.add(formRow(item.name, subtitle: item.why.isEmpty ? "Unmatched \(item.kind)" : "Left out: \(item.why)",
                                    icon: IconTile("exclamationmark.triangle", color: .systemOrange)),
                            separatorInset: 48)
            }
            for item in plan.taken {
                preview.add(formRow(item.name, subtitle: "Left out: taken away from its recording",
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
                            if let prev = paired[next.lectures[i].id], prev.picked {
                                next.lectures[i].transcript = prev.transcript
                                next.lectures[i].transcriptPath = prev.transcriptPath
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
        guard let path = sender.selectedItem?.representedObject as? String else { return }  // the row's first entry is what it has
        plan.lectures[i].transcript = path.isEmpty ? "" : URL(fileURLWithPath: path).lastPathComponent
        plan.lectures[i].transcriptPath = path
        plan.lectures[i].audioOnly = path.isEmpty
        transferPlan = plan
        fillIntegrations()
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
        let folder = meetingsDir, later = folderIsOpen()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)   // a new Mac has none before the first answer
        writeTransferPairings(plan.lectures, to: transferPairingsFile())
        transferBusy = true
        transferNote = "Importing…"
        fillIntegrations()
        let paths = transferPaths
        let source = transferSource
        let pairings = transferPairingsFile()
        DispatchQueue.global(qos: .userInitiated).async {
            let (report, error, files) = importTransfer(paths: paths, source: source, pairings: pairings, later: later)
            DispatchQueue.main.async {
                self.transferBusy = false
                if error.isEmpty {
                    self.transferReport = report
                    self.transferNote = "Import finished."
                    (NSApp.delegate as? App)?.imported(files, into: folder)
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
        b.contentTintColor = .labelColor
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
            let disconnect = glassButton("Disconnect", role: .remove, target: self, action: #selector(canvasDisconnectClicked))
            disconnect.isEnabled = !canvasBusy
            let who = account.user.isEmpty ? account.url : "\(account.user) · \(account.url)"
            card.add(formRow("Canvas", subtitle: who,
                             icon: IconTile("building.columns.fill", color: .systemOrange),
                             accessory: hstack([valueLabel(canvasBusy ? "Working…" : "\(account.courses.count) classes"), disconnect], spacing: 12)),
                     separatorInset: 48, minHeight: 48)
            if !account.courses.isEmpty {
                card.add(canvasClassListHeader(), separatorInset: 48)
            }
            if canvasClassListOpen {
                for course in account.courses {
                    let detail = [course.code, course.name].filter { !$0.isEmpty && $0 != course.className }.joined(separator: " · ")
                    let remove = glassButton("Remove", role: .remove, target: self, action: #selector(canvasRemoveClicked(_:)))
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
            check.isEnabled = !canvasBusy
            words.isEnabled = !canvasBusy
            card.add(formRow("Documents", subtitle: "Each class gets the words that only its Canvas files use. The files stay in Meetings/Canvas.",
                             icon: IconTile("doc.text.fill", color: .systemOrange),
                             accessory: hstack([check, words], spacing: 8)), separatorInset: 48, minHeight: 48)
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
        canvasURLField.window?.makeFirstResponder(nil)   // the pane is not redrawn while a field is being typed in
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
            let heading = label(source.rawValue.prefix(1).uppercased() + source.rawValue.dropFirst(), size: 11, weight: .semibold, color: .secondaryLabelColor)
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
        let extras = classNames()
        let dicts = loadClassDictionaries(extra: extras)
        let models = chosenModelLanguages()
        let now = DictionaryShown(dicts: dicts, models: models, busy: dictionaryBusy, note: dictionaryNote)
        guard now != dictionaryShown else { return }
        dictionaryShown = now
        page.clear()
        let intro = wrappingLabel("Each class has its own dictionary of keywords and jargon. A class in another language says so here. Refresh gathers terms from that class's documents: connect Canvas, or put files in Meetings/Canvas/, in a folder named after the class. Open the word list to edit it by hand.",
                                  size: 12, color: .secondaryLabelColor)
        let introPad = hstack([intro], spacing: 0)
        introPad.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        intro.translatesAutoresizingMaskIntoConstraints = false
        intro.widthAnchor.constraint(equalTo: introPad.widthAnchor, constant: -8).isActive = true
        page.add(introPad, after: 16)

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
                let refresh = glassButton(dictionaryBusy ? "Reading…" : "Refresh from documents",
                                          target: self, action: #selector(dictionaryRefreshClicked(_:)))
                refresh.identifier = .init(dict.name)
                refresh.isEnabled = !dictionaryBusy
                let open = glassButton("Open word list", target: self, action: #selector(dictionaryOpenClicked(_:)))
                open.identifier = .init(dict.name)
                open.isEnabled = dict.hasFile && !dictionaryBusy
                open.toolTip = shortHomePath(dict.file)
                let count = dict.terms.isEmpty ? "No terms yet" : (dict.terms.count == 1 ? "1 term" : "\(dict.terms.count) terms")
                card.add(formRow(count, subtitle: dict.about.isEmpty ? dict.documentNote : "\(dict.about) · \(dict.documentNote)",
                                 icon: IconTile("character.book.closed.fill", color: dict.terms.isEmpty ? .systemGray : .systemIndigo),
                                 accessory: hstack([refresh, open], spacing: 8)),
                         separatorInset: 48, minHeight: 48)
                card.add(languageRow(dict, models), separatorInset: 48, minHeight: 48)
                if !dict.terms.isEmpty {
                    card.add(dictionaryTermBlock(dict.terms), separatorInset: 14, vertical: 12, minHeight: 36)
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

    private func languageRow(_ dict: ClassDictionary, _ models: ModelLanguages) -> NSView {
        let popup = NSPopUpButton()
        for code in models.offered.union([dict.language]).sorted(by: { $0 == englishCode || $1 != englishCode && languageName($0) < languageName($1) }) {
            popup.addItem(withTitle: languageName(code))
            popup.lastItem?.representedObject = code
            if code == dict.language { popup.select(popup.lastItem) }
        }
        popup.identifier = .init(dict.name)
        popup.target = self
        popup.action = #selector(dictionaryLanguagePicked(_:))
        popup.setAccessibilityLabel("Language of \(dict.name)")
        let warning = models.warning(dict.language)
        let about = dict.language == englishCode ? "What the lectures are in. The menu has the languages that both chosen models know."
            : warning.isEmpty ? leftOutNote : warning
        return formRow("Language", subtitle: about,
                       icon: IconTile("globe", color: warning.isEmpty ? .systemTeal : .systemOrange), accessory: popup)
    }

    @objc private func dictionaryLanguagePicked(_ sender: NSPopUpButton) {
        guard let name = sender.identifier?.rawValue, !name.isEmpty, let code = sender.selectedItem?.representedObject as? String,
              code != classLanguage(name) else { return }
        do {
            try setClassLanguage(name, code)
            dictionaryNote = "New recordings of \(name) are transcribed in \(languageName(code)). Drafts that still wait for the accurate pass are made again. Finished transcripts stay as they are."
        } catch {
            dictionaryNote = "Could not change the language of \(name): \(error.localizedDescription)"
            dictionaryShown = nil   // the menu goes back to the language it still is
        }
        fillDictionary()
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
        lecternCloud.onChange = { [weak self] in self?.syncSettings() }
        let page = pages[.models]!
        guard catalog != nil else {
            modelNote.stringValue = "Model list missing (\(modelCatalogURL().path))."
            page.add(modelNote)
            if lecternCloud.shown { page.section("Lectern Cloud", lecternCloud.view, footnote: lecternCloud.note) }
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
        page.section(nil, macCard)
        page.section("Recommended for this Mac", recommendCard, footnote: modelNote)
        page.section(intelMac ? "Models for this Mac" : "Draft marketplace", draftMarket)
        // An Intel Mac has no accurate pass of its own, so these are for the other machine that does it.
        if !intelMac || !accurateHost().isEmpty { page.section("Accurate pass marketplace", accurateMarket) }
        if lecternCloud.shown { page.section("Lectern Cloud", lecternCloud.view, footnote: lecternCloud.note) }
        page.section("Cloud clients", cloudAssignCard)
        page.section(nil, cloudClientsCard, footnote: cloudNote)
        page.section("Naming scheme", schemeCard, footnote: schemeNote)
        if !intelMac { page.section("Lecture naming", namerCard, footnote: namerNote) }   // its model needs Apple Silicon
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

    /// Why there is no accurate pass while nobody has chosen a model for it. None is in use then.
    private func accurateWaits() -> String? {
        savedModelChoice() == nil && loadCloudStore().accurate == nil && !draftsOnly(host: accurateHost()) ? noAccuratePass(host: accurateHost())?.title : nil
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
                       accurate: true, inUseId: accurateWaits() == nil ? ids.accurate : "", cloudOn: cloud.accurate != nil, recommendedId: rec.accurate)
    }

    /// This Mac as About This Mac shows it: its picture, its name, and what decides which models fit.
    private func macSummary(_ specs: [(name: String, value: String)]) -> NSView {
        let name = machineName()
        // macOS draws the model and colour this copy runs on, so a new Mac needs nothing here.
        let picture = NSImageView(image: NSImage(named: NSImage.computerName) ?? NSImage())
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.setAccessibilityLabel(name.model)
        picture.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([picture.widthAnchor.constraint(equalToConstant: 104),
                                     picture.heightAnchor.constraint(equalToConstant: 104)])
        var titles: [NSView] = [label(name.model, size: 20, weight: .bold)]
        if !name.detail.isEmpty { titles.append(label(name.detail, size: 11, color: .secondaryLabelColor)) }
        titles.forEach { $0.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal) }

        let names = vstack(specs.map { label($0.name, size: 12) }, spacing: 4, align: .trailing)
        let values = vstack(specs.map { spec in
            let value = label(spec.value, size: 12, color: .secondaryLabelColor)
            value.lineBreakMode = .byTruncatingMiddle
            // A long host or client name shortens before the name of the Mac does.
            value.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            return value
        }, spacing: 4)
        let table = hstack([names, values], spacing: 10)
        table.setHuggingPriority(.defaultHigh, for: .horizontal)
        let row = hstack([picture, textColumn(titles), table], spacing: 14)
        row.distribution = .fill
        return row
    }

    private func refreshMarket() {
        guard let catalog else { return }
        let ids = currentModelIds()
        let rec = recommendedPair(catalog)
        let host = accurateHost()
        var specs = [("Chip", machineChip()), ("Memory", "\(machineMemoryGB()) GB"), ("macOS", machineMacOS())]
        let cloud = loadCloudStore()
        if !host.isEmpty, cloud.accurate == nil, ids.accurate != "off" { specs.append(("Accurate pass", "On \(host)")) }
        if let draft = cloudClient(id: cloud.draft) { specs.append(("Draft", "On \(draft.name)")) }
        if let accurate = cloudClient(id: cloud.accurate) { specs.append(("Accurate pass", "On \(accurate.name)")) }
        macCard.removeAllRows()
        macCard.add(macSummary(specs), vertical: 6)

        recommendCard.removeAllRows()
        let fastName = catalog.fast.first { $0.id == rec.fast }?.name ?? rec.fast
        let accName = catalog.accurate.first { $0.id == rec.accurate }?.name ?? rec.accurate
        let waits = accurateWaits()
        let usingRec = waits == nil && ids.fast == rec.fast && ids.accurate == rec.accurate && cloud.draft == nil && cloud.accurate == nil
        let accurateWhere: String = {
            if let waits { return "\(waits)." }
            if let client = cloudClient(id: cloud.accurate) { return "On \(client.name)." }
            if draftsOnly(host: host) { return "Only when you press Run now on Activity." }
            return host.isEmpty ? "Overnight on this Mac." : "On the GPU host."
        }()
        recommendCard.add(formRow(intelMac ? "Transcript" : "Draft", subtitle: intelMac ? "At night, \(Night.saved().hours), while this Mac is awake and plugged in."
                                      : cloudClient(id: cloud.draft) == nil ? "Minutes after a recording lands." : "Sent to the cloud client.",
                                  icon: IconTile("hare.fill", color: .systemTeal),
                                  accessory: valueLabel(cloudClient(id: cloud.draft)?.name ?? fastName)), separatorInset: 48)
        if !onlyTranscript(host: host) {
            recommendCard.add(formRow("Accurate pass", subtitle: accurateWhere,
                                      icon: IconTile("sparkles", color: .systemPurple),
                                      accessory: valueLabel(cloudClient(id: cloud.accurate)?.name ?? accName)), separatorInset: 48)
        }
        let what = intelMac && host.isEmpty ? "model" : "pair"
        recommendCard.add(formRow(usingRec ? "Using the recommended \(what)" : "Recommended \(what)",
                                  subtitle: rec.reason,
                                  icon: IconTile("checkmark.seal.fill", color: .systemBlue),
                                  accessory: usingRec ? valueLabel("In use") : marketButton(title: "Use recommended", id: rec.level, action: #selector(useRecommended), primary: true)),
                          separatorInset: 48)

        syncMarketList(draftMarket, rows: &draftMarketRows, key: &draftMarketKey, options: catalog.fast,
                       accurate: false, inUseId: ids.fast, cloudOn: cloud.draft != nil, recommendedId: rec.fast)
        syncMarketList(accurateMarket, rows: &accurateMarketRows, key: &accurateMarketKey, options: catalog.accurate,
                       accurate: true, inUseId: accurateWaits() == nil ? ids.accurate : "", cloudOn: cloud.accurate != nil, recommendedId: rec.accurate)
        modelNote.stringValue = intelMac ? "Lectern downloads the model you pick, and uses it from the next night. Transcripts already finished are left alone."
            : "Pick a draft for the fast pass and a model for the accurate pass. Lectern downloads the models you pick. Next run uses them. Transcripts already finished are left alone."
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
        (NSApp.delegate as? App)?.downloadChosenModels(overnight: true)
        syncSettings()
    }

    @objc private func useMarketModel(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue else { return }
        let ids = currentModelIds()
        var fast = ids.fast, accurate = ids.accurate
        // With the first questions unanswered nobody has chosen that one, so it is one that fits this Mac.
        if let catalog, savedModelChoice() == nil, loadSetup()?.completed == false { accurate = recommendedPair(catalog).accurate }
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
        (NSApp.delegate as? App)?.downloadChosenModels(overnight: raw.hasPrefix("accurate:"))
        syncSettings()
    }

    private func fillCloudPopup(_ popup: NSPopUpButton, selected: String?, drafts: Bool) {
        popup.removeAllItems()
        popup.addItem(withTitle: "On this Mac")
        popup.lastItem?.representedObject = ""
        for client in loadCloudStore().clients {
            // Its model is the accurate one already. A second pass would send the lecture again, in small pieces, and cost its hours twice.
            if !drafts, isLecternCloud(client), client.id != selected { continue }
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
        lecternCloud.fill()
        let others = store.clients.filter { !lecternCloud.shown || $0.id != store.lecternCloud?.id }
        cloudAssignCard.removeAllRows()
        fillCloudPopup(cloudDraftPopup, selected: store.draft, drafts: true)
        fillCloudPopup(cloudAccuratePopup, selected: store.accurate, drafts: false)
        cloudAssignCard.add(formRow(intelMac ? "Transcript" : "Draft", subtitle: intelMac ? "Made at night, also by a cloud client. On this Mac keeps the local model." : "The fast pass, minutes after a recording lands. On this Mac keeps the local model.",
                                    icon: IconTile("hare.fill", color: .systemTeal),
                                    accessory: cloudDraftPopup), separatorInset: 48)
        cloudAssignCard.add(formRow("Accurate pass", subtitle: intelMac ? "A second look, only by a cloud client. On this Mac means none." : "The second pass. A cloud client runs whenever a draft is waiting.",
                                    icon: IconTile("sparkles", color: .systemPurple),
                                    accessory: cloudAccuratePopup), separatorInset: 48)

        cloudClientsCard.removeAllRows()
        if others.isEmpty {
            cloudClientsCard.add(formRow("No cloud clients yet",
                                         subtitle: "Pick a provider, then paste its key. Lectern fills in the usual model.",
                                         icon: IconTile("cloud", color: .systemBlue),
                                         accessory: glassButton("Add a cloud client", target: self, action: #selector(addCloudClient))),
                                  separatorInset: 48)
        } else {
            for client in others {
                var uses: [String] = []
                if store.draft == client.id { uses.append("Draft") }
                if store.accurate == client.id { uses.append("Accurate pass") }
                let key = cloudHasKey(client.id) ? client.readyLabel : "No API key"
                let used = uses.isEmpty ? "Not assigned" : uses.joined(separator: " and ")
                let edit = glassButton("Edit", size: .small, target: self, action: #selector(editCloudClientRow(_:)))
                edit.identifier = NSUserInterfaceItemIdentifier(client.id)
                let remove = glassButton("Remove", role: .remove, size: .small, target: self, action: #selector(removeCloudClientRow(_:)))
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
        (NSApp.delegate as? App)?.unsaySkipped()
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
        let page = pages[.recording]!, general = pages[.general]!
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
        softenSwitch.target = self
        softenSwitch.action = #selector(toggleSoften)
        let audio = CardView()
        audio.add(formRow("Input", subtitle: "Automatic uses this Mac's microphone, or a desk mic, while AirPods are connected.",
                          icon: IconTile("mic.fill", color: .systemRed), accessory: micInputPopup), separatorInset: 48)
        audio.add(formRow("Input volume", subtitle: "The level of the microphone a recording will use.",
                          icon: IconTile("speaker.wave.2.fill", color: .systemBlue),
                          accessory: hstack([micVolumeSlider, micVolumeLabel], spacing: 8)), separatorInset: 48)
        audio.add(formRow("Quality", subtitle: "The Inbox recording. Standard is 96 kbps, enough for a lecture.",
                          icon: IconTile("waveform", color: .systemPurple), accessory: audioQualityPopup), separatorInset: 48)
        audio.add(formRow("Microphone mode", subtitle: "Voice Isolation can filter out a lecturer across the room. macOS has the choice in Control Center.",
                          icon: IconTile("person.wave.2.fill", color: .systemTeal),
                          accessory: hstack([micModeLabel, glassButton("Change…", target: self, action: #selector(chooseMicMode))], spacing: 8)), separatorInset: 48)
        audio.add(formRow("Soften my typing", subtitle: "While the microphone records, Lectern notes when keys are pressed, never which. It then saves a second copy for playback with the clicks turned down. Transcripts use the original.",
                          icon: IconTile("keyboard", color: .systemGray), accessory: softenSwitch), separatorInset: 48)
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
                            subtitle: "The Dock icon and the main window stay. Turn this back on in Settings → Menu bar.",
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
        pages[.menuBar]!.section(nil, menuBar)   // the pane has its name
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
        setup.add(formRow("Set up…", subtitle: "Where recordings go, which \(intelMac ? "model" : "models"), and the 1:30 wake.",
                          icon: IconTile("slider.horizontal.3", color: .systemBlue),
                          accessory: glassButton("Open", target: self, action: #selector(setupClicked))), separatorInset: 48)
        setup.add(formRow("Advanced settings…", subtitle: "Tuning for transcription, sorting and the watchdog.",
                          icon: IconTile("wrench.and.screwdriver.fill", color: .systemGray),
                          accessory: glassButton("Open", target: self, action: #selector(advancedClicked))), separatorInset: 48)
        setup.add(formRow("Factory reset…", subtitle: "Put every setting back to how Lectern shipped. Recordings and transcripts stay.",
                          icon: IconTile("arrow.counterclockwise", color: .systemRed),
                          accessory: glassButton("Reset…", role: .remove, target: self, action: #selector(factoryResetClicked))),
                  separatorInset: 48)
        general.section("App icon", iconPicker.card, footnote: iconPicker.footnote)
        more.scheduleCleared = { [weak self] in self?.scheduleCleared() ?? false }
        more.build(in: general)
        general.section("Setup", setup)

        let folders = CardView()
        folders.add(formRow("Transcripts", icon: IconTile("folder.fill", color: .systemBlue),
                            accessory: glassButton("Show", target: self, action: #selector(transcriptsClicked))), separatorInset: 48)
        folders.add(formRow("Inbox", icon: IconTile("tray.fill", color: .systemIndigo),
                            accessory: glassButton("Show", target: self, action: #selector(inboxClicked))), separatorInset: 48)
        folders.add(formRow("Log", icon: IconTile("list.bullet.rectangle.fill", color: .systemGray),
                            accessory: glassButton("Show", target: self, action: #selector(logClicked))), separatorInset: 48)
        general.section("Folders", folders)
    }

    @objc func setupClicked() { onSetup() }
    @objc private func replayOnboardingClicked() { onReplayOnboarding() }
    @objc private func advancedClicked() { onAdvanced() }
    @objc private func factoryResetClicked() { onFactoryReset() }

    /// After Settings → Factory reset…: drop typed Canvas secrets and refill every page from the defaults.
    /// `phoneProblem`: what could not be done when the link to the iPhone and iPad was turned off.
    func reloadAfterFactoryReset(phoneProblem: String = "") {
        buildPanes()
        canvasURLDraft = ""
        canvasTokenDraft = ""
        canvasTokenField.stringValue = ""
        canvasURLField.stringValue = ""
        canvasNote = ""
        phoneCard.reset(phoneProblem)
        more.reset()
        redrawMarks()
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
        micModeLabel.stringValue = MicMode.current.title
        softenSwitch.state = KeyClickPref.on ? .on : .off
        if let i = AudioPref.qualities.firstIndex(where: { $0.id == AudioPref.quality }) {
            audioQualityPopup.selectItem(at: i)
        }
        syncHotKey()
        iconPicker.sync()
        more.sync()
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
        switch settingsMade?.current {
        case .models: syncModelsPage()
        case .recording: syncSettingsPage()
        default: break
        }
    }

    private func namerOption() -> ModelOption? {
        catalog?.text?.first { $0.id == "qwen3-06b" } ?? catalog?.text?.first
    }

    private func namerDownloaded() -> Bool {
        guard let inv = lastModelInventory else { return false }
        let repo = namerOption()?.mlx ?? "mlx-community/Qwen3-0.6B-4bit"
        return inv.items.contains { $0.id == "hf:\(repo)" && $0.isComplete }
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
        // What runs it comes with the accurate pass, or with Download.
        let byItself = FileManager.default.fileExists(atPath: venvPython()) ? "The first lecture name may download it. " : ""
        namerNote.stringValue = "Optional. \(byItself)If it is missing or fails, Lectern keeps the current naming and still finishes the transcript."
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
        let fillModels = fillingAllPages || settingsMade?.current != .recording
        let fillSettings = fillingAllPages || settingsMade?.current != .models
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
                let remove = glassButton("Remove", role: .remove, size: .small, target: self, action: #selector(removeDownloaded(_:)))
                remove.identifier = NSUserInterfaceItemIdentifier(item.id)
                accessory = hstack([valueLabel(item.size), remove], spacing: 8)
            }
            downloadsCard.add(formRow(item.name, subtitle: "\(item.role) · \(item.isComplete ? item.status : "Not complete")",
                                      icon: IconTile(item.canRemove ? "externaldrive" : "checkmark.circle.fill",
                                                     color: item.canRemove ? .systemOrange : .systemGreen),
                                      accessory: accessory),
                              separatorInset: 48)
        }
        if inv.unusedBytes > 0 {
            downloadsCard.add(formRow("Unused downloads", subtitle: "Free \(inv.unused) without changing the models in use.",
                                      icon: IconTile("trash", color: .systemRed),
                                      accessory: glassButton("Remove unused", role: .remove, target: self, action: #selector(removeUnusedDownloads))),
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

    @objc private func toggleSoften() { UserDefaults.standard.set(softenSwitch.state == .on, forKey: KeyClickPref.onKey) }

    @objc private func chooseMicMode() { MicMode.choose() }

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
    /// The page on screen updates now. Other pages wait until they are opened.
    func fill(_ s: PipelineStatus) {
        let files = { (s: PipelineStatus) in s.inboxItems.map(\.name) + s.failed.map(\.file.path) + s.lectures.map { "\($0.json.path) \($0.isFinal)" } }
        let moved = files(s) != files(lastStatus)
        lastStatus = s
        if moved { onFilesChanged() }
        syncSidebar()
        if let cls = recordings.classFilter, !side.contains(where: { if case .lectures(cls, _) = $0 { return true } else { return false } }) {
            recordings.setClass(nil)   // the last lecture of the class is gone, and its row with it
            markSidebar()
        }
        fillVisiblePage()
        syncTitle()
        handOverWindow?.reload(s)
        if let settingsMade, settingsMade.window.isVisible { fillPage(settingsMade.current) }
    }

    /// Self-test dumps every page, so those builds still fill the whole window.
    func fillAllPages() {
        buildPanes()
        for page in Page.main { fillPage(page) }
        fillDictionary()
        fillIntegrations()
        fillingAllPages = true
        syncSettingsControls()
        namingSchemeWindow?.sync()
        rebuildModelsPage()
        rebuildSettingsPage()
        fillingAllPages = false
    }

    private func fillVisiblePage() { fillPage(current) }

    /// What the panes of Settings are made of. Built when the first of them is filled, so that the window does not wait for them as Lectern opens.
    private func buildPanes() {
        guard !panesBuilt else { return }
        panesBuilt = true
        buildModels()
        buildSettings()
        buildCanvasFields()
        buildTransferFields()
    }
    private var panesBuilt = false

    private func fillPage(_ page: Page) {
        if page.inSettings { buildPanes() }
        switch page {
        case .today: today.fill(lastStatus)
        case .activity: activity.fill(lastStatus)
        case .lectures: fillLectures(lastStatus)
        case .schedule: fillSchedule()
        case .dictionary: fillDictionary()
        case .integrations: fillIntegrations()
        case .account: MainActor.assumeIsolated { accountCard.fill() }
        case .general, .menuBar: syncSettingsControls()
        case .models:
            syncSettingsControls()
            syncModelsPage()
            lecternCloud.look()
        case .recording:
            syncSettingsControls()
            syncSettingsPage()
        }
    }

    func refresh() {
        onRefresh()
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
        let saved = savedSlots
        let work = classScan()
        DispatchQueue.global(qos: .utility).async {
            let found = work()
            DispatchQueue.main.async {
                self.missedScanning = false
                self.savedSlots.subtract(saved)
                let changed = found != self.scan
                self.scan = found
                if self.window.isVisible, changed { self.fill(self.lastStatus) }
                if self.missedScanWanted {
                    self.missedScanWanted = false
                    if self.window.isVisible { self.scanMissed() }
                }
            }
        }
    }

    /// The missed list and the pages in one go, for a self-test that dumps the window right after.
    func fillNow(_ s: PipelineStatus) {
        scan = classScan()()
        fill(s)
    }

    /// Settings on a pane, or on the one it was closed on.
    func showSettings(_ pane: Page? = nil) {
        settingsWindow.show(pane)
        if timer == nil { startRefreshing() }
    }

    /// Runs while this window or Settings is open, and does nothing while neither can be seen.
    private func startRefreshing() {
        refreshOwed = false
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            self?.refreshOwed = true
            self?.catchUp()
        }
    }
    /// Not behind another window, not in the Dock, not on another desktop: this window or Settings. As on Today, a test's
    /// window only has to be open. LECTERN_TEST_COVERED=1, or a file that says covered, hides both in the test bed.
    private var canBeSeen: Bool {
        if stayingOutOfTheWay, let forced = env["LECTERN_TEST_COVERED"], !forced.isEmpty,
           forced == "1" || (try? String(contentsOfFile: forced, encoding: .utf8))?.hasPrefix("covered") == true { return false }
        return [window, settingsMade?.window, handOverWindow?.window].compactMap { $0 }.contains { $0.isVisible && (stayingOutOfTheWay || $0.occlusionState.contains(.visible)) }
    }
    /// What the timers owe, once a window can be seen: at their tick, or as soon as one is back.
    private func catchUp() {
        guard refreshOwed || liveOwed, canBeSeen else { return }
        if liveOwed { liveOwed = false; if liveTimer != nil { updateLive() } }
        if refreshOwed { refreshOwed = false; if timer != nil { refresh() } }
    }
    private func watchSight(of window: NSWindow) {
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in self?.catchUp() }
    }
    /// Settings or Hand Over Lectures is up and the main window is not.
    var onlySettingsShown: Bool { otherShown && !window.isVisible }
    /// Settings or Hand Over Lectures is up. Both show what the refresh reads.
    private var otherShown: Bool { settingsMade?.window.isVisible == true || handOverWindow?.window.isVisible == true }

    func show(_ page: Page? = nil) {
        if let page, page.inSettings { showSettings(page); return }
        if !window.isVisible {
            fill(lastStatus)   // what was known last, until the new status is read
            if !window.setFrameUsingName(Self.frameName) { window.center() }
        }
        if let page { select(page) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        refresh()
        startRefreshing()
        liveTimer?.invalidate()
        liveTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.liveOwed = true
            self?.catchUp()
        }
        onWindowShown()
    }

    /// Rebuild after something the app did, such as an accurate pass starting or finishing.
    func noteChange() {
        guard window.isVisible || otherShown else { return }
        refresh()
    }

    func windowWillClose(_: Notification) {
        today.console.stopMeter()
        recordings.pause()
        if !otherShown { timer?.invalidate(); timer = nil }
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
        host.layoutSubtreeIfNeeded()
        makeRoomForToast(card.frame.height + 10)
    }

    func hideDraftToast() {
        guard draftToast != nil else { return }
        draftToast?.removeFromSuperview()
        draftToast = nil
        makeRoomForToast(0)
    }

    /// Start the page below the draft card, so the card never covers Record or Stop & save. A scrolled page stays where it is.
    private func makeRoomForToast(_ height: CGFloat) {
        let scroll = pages[current]?.scroll
        let atTop = scroll.map { $0.contentView.bounds.minY <= -$0.contentInsets.top + 1 } ?? false
        detail.view.additionalSafeAreaInsets.top = height
        window.contentView?.layoutSubtreeIfNeeded()
        if atTop, let scroll {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: -scroll.contentInsets.top))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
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
        var lines = ["sidebar: " + demoSidebar().map { row in row.title + (row.count > 0 ? " \(row.count)" : "") }.joined(separator: ", "),
                     "console menus: " + today.console.choices,
                     "toolbar menu: " + toolbarMenu(recording: false).joined(separator: ", "),
                     "toolbar menu while recording: " + toolbarMenu(recording: true).joined(separator: ", "),
                     "class menu: " + classMenu().joined(separator: ", "),
                     "Lectern menu: " + (NSApp.mainMenu?.items.first?.submenu?.items ?? [])
                         .filter { !$0.isSeparatorItem }.map(\.title).joined(separator: ", "),
                     "class icons this macOS has no picture for: " + ClassIcons.missing.joined(separator: ", ")]
        for p in Page.shown {
            lines.append("[\(p.title)]")
            lines += pageLines(p)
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
        for p in Page.shown {
            select(p)
            (p.inSettings ? settingsWindow.window : window).contentView?.layoutSubtreeIfNeeded()
            if p == .lectures {
                png(recordings, image.deletingLastPathComponent().appendingPathComponent("page-lectures.png"))
            } else {
                let doc = pages[p]!.scroll.documentView!
                png(doc, image.deletingLastPathComponent().appendingPathComponent("page-\(p.title.lowercased().replacingOccurrences(of: " ", with: "-")).png"))
            }
        }
        select(first)
        png(window.contentView!, image)
    }

    /// Tests: what the toolbar's Record menu offers when it opens. recording: as if something records, or as if nothing does.
    func toolbarMenu(recording: Bool? = nil) -> [String] {
        guard let menu = recordItem?.menu else { return [] }
        let real = live
        defer { live = real }
        if let recording { live = { (recording ? "Calculus" : "", "", "") } }
        menu.delegate?.menuNeedsUpdate?(menu)
        return menu.items.filter { !$0.isSeparatorItem }.map(\.title)
    }

    /// Tests: the toolbar's Record or Stop, and what it says about itself.
    func uitestRecordItem() -> String {
        recordItem.map { [$0.label, $0.title, $0.toolTip ?? "", $0.image?.accessibilityDescription ?? "no picture"].joined(separator: " | ") } ?? "none"
    }

    /// Self-test: the right-click menu of the first class.
    private func classMenu() -> [String] {
        guard let cls = classNames().first else { return [] }
        let menu = NSMenu()
        fillClassMenu(menu, cls)
        return menu.items.filter { !$0.isSeparatorItem }.map(\.title)
    }
    /// UI test: the right-click menu of a class. `pick` is a submenu and a line of it, "Icon > Atom". The answer is the
    /// line that has the tick in that submenu now, or nil when there is no such submenu or line.
    func uitestClassMenu(_ cls: String, _ path: [String], pick: Bool) -> String? {
        func submenu() -> NSMenu? {
            let menu = NSMenu()
            fillClassMenu(menu, cls)
            return path.first.flatMap { menu.item(withTitle: $0)?.submenu }
        }
        guard path.count == 2, let lines = submenu() else { return nil }
        let line = lines.indexOfItem(withTitle: path[1])
        guard line >= 0 else { return nil }
        if pick { lines.performActionForItem(at: line) }
        return submenu()?.items.filter { $0.state == .on }.map(\.title).joined(separator: ", ")
    }

    /// UI test: the colour of a class's dot in the sidebar as it was made, by the name in the menu. Else what is missing: the class itself, or only
    /// the view of its row, which macOS makes when it lays the sidebar out.
    func uitestDot(_ cls: String) -> String {
        guard let row = side.firstIndex(where: { if case .lectures(cls, _) = $0 { return true } else { return false } }) else { return "gone: the sidebar has no such class" }
        guard let image = (sidebar.view(atColumn: 0, row: row, makeIfNecessary: false) as? SideCell)?.plainImage,
              let bits = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 9, pixelsHigh: 9, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                          isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bits), let light = NSAppearance(named: .aqua) else { return "not made yet: the class is in the sidebar, its row has no view" }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        light.performAsCurrentDrawingAppearance { image.draw(in: NSRect(x: 0, y: 0, width: 9, height: 9)) }
        NSGraphicsContext.restoreGraphicsState()
        guard let dot = bits.colorAt(x: 4, y: 4) else { return "not drawn" }
        let now = [dot.redComponent, dot.greenComponent, dot.blueComponent]
        func far(_ c: ClassColour) -> CGFloat { zip(now, [16, 8, 0]).map { abs($0 - CGFloat(c.light >> $1 & 255) / 255) }.reduce(0, +) }
        return ClassColours.palette.min { far($0) < far($1) }?.name ?? "no colour"
    }

    /// The ways to Hand Over Lectures: the right-click menu of a class, that of a lecture (by its row), or the toolbar.
    func uitestHandOver(_ from: String) -> Bool {
        let menu = NSMenu()
        if from == "toolbar" {
            guard let item = handOverItem, let action = item.action else { return false }
            return NSApp.sendAction(action, to: item.target, from: item)
        }
        if let row = Int(from) { recordings.uitestRowMenu(row, menu) } else { fillClassMenu(menu, from) }
        let line = menu.indexOfItem(withTitle: "Hand Over Lectures…")
        guard line >= 0 else { return false }
        menu.performActionForItem(at: line)
        return true
    }

    /// Self-test: the Lectures page's Copy, drag and Share, and the Draft/Final badges (RecordingBrowser.selftestActions).
    func selftestLectureActions(to url: URL) {
        try? (recordings.selftestActions().joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// Record or Stop on Today's card, the same as a click.
    func demoRecord() { today.console.recordClicked() }
    func demoStop() { today.console.stopClicked() }
    func uitestLevels() -> (bars: [CGFloat], moving: Bool) { today.console.levels }
    /// The sidebar's rows, for the tests.
    func demoSidebar() -> [(title: String, image: NSImage?, heading: Bool, selected: Bool, count: Int)] {
        side.enumerated().map { i, row in
            switch row {
            case .heading(let text): return (text, nil, true, false, 0)
            case .page(let page): return (page.title, NSImage(systemSymbolName: page.symbol, accessibilityDescription: nil), false, i == sidebar.selectedRow, 0)
            case .lectures(let cls, let count):
                return (cls.map { $0.isEmpty ? "Unsorted" : $0 } ?? "All Lectures",
                        cls.map { classMark($0, size: 10) } ?? NSImage(systemSymbolName: Page.lectures.symbol, accessibilityDescription: nil),
                        false, i == sidebar.selectedRow, count)
            }
        }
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

    /// The page the steps after this one read: one of the window's, or a pane of Settings. As by hand, Settings is open
    /// while one of its panes is looked at, and closed for a page of the window.
    private var uitestPage: Page = .today {
        didSet { if !uitestPage.inSettings { settingsMade?.window.orderOut(nil) } }
    }
    /// The Settings window, once it was opened.
    var uitestSettings: NSWindow? { settingsMade?.window }
    /// The sidebar's list, all that is in the sidebar, and the card that follows a draft. None is part of the page.
    var uitestSidebar: NSTableView { sidebar }
    var uitestSidebarViews: [NSView] { [sidebar, settingsButton] }
    var uitestCard: NSView? { draftToast }
    /// What a click on a class in the week opened. The window of a test is never on the screen, so there it is not shown over anything.
    var uitestSlot: NSView? { current == .schedule ? slotPopover?.contentViewController?.view : nil }

    func uitestSelect(_ page: Page) {
        // Settings opens the way it does by hand, which also decides where the keyboard goes.
        if page.inSettings { settingsWindow.show(page) } else { select(page) }
        uitestPage = page
        if page.inSettings { settingsWindow.window.contentView?.layoutSubtreeIfNeeded() }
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

    func uitestSweepList() -> [String] {
        select(.lectures)
        return recordings.uitestSweepList { select(.today); select(.lectures) }
    }

    func uitestNameSpeaker(_ row: Int, _ name: String?, reset: Bool) -> String { recordings.uitestNameSpeaker(row, name, reset: reset) }
    func uitestForgetNames() { recordings.uitestForgetNames() }

    func uitestSeekWord() -> Double? {
        recordings.uitestSeekWord()
    }

    func uitestCorrect(_ words: String, menu line: String? = nil) -> [String]? { recordings.uitestCorrect(words, menu: line) }
    func uitestRetype(_ old: String, _ new: String) -> Bool { recordings.uitestRetype(old, new) }
    func uitestEditorFits() -> Bool? { recordings.uitestEditorFits() }

    func uitestPlayerTime() -> Double {
        recordings.uitestPlayerTime()
    }

    func uitestPlaying() -> Bool { recordings.uitestPlaying() }

    func uitestLectureText() -> String {
        recordings.dumpLines().joined(separator: "\n")
    }

    /// The first thing on a page that is built from its contents. Another one after the page was built again.
    /// On Today the first is the card with Record, which stays when the page is built again.
    func uitestPageTop() -> NSView? { uitestPage == .today ? pages[.today]?.column.arrangedSubviews.last : pages[uitestPage]?.column.arrangedSubviews.first }

    func uitestPageText() -> String { pageLines(uitestPage).joined(separator: "\n") }

    /// A search the way it is typed: into the toolbar's field, from whatever page is up. False without that field.
    func uitestFind(_ text: String) -> Bool {
        guard let field = searchItem?.searchField else { return false }
        field.stringValue = text
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
        uitestPage = current
        window.contentView?.layoutSubtreeIfNeeded()
        return true
    }

    /// A click on a class in the sidebar. No name is all lectures. False when the sidebar has no such class.
    func uitestClass(_ name: String) -> Bool {
        let wanted = name.isEmpty ? nil : name == "Unsorted" ? "" : name
        let row = side.firstIndex { if case .lectures(let cls, _) = $0 { return cls == wanted } else { return false } }
        guard let row else { return false }
        sidebar.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        uitestPage = .lectures
        window.contentView?.layoutSubtreeIfNeeded()
        return true
    }

    /// The page's own words only. Its title is not in here, so a blank page fails its check.
    private func pageLines(_ page: Page) -> [String] {
        if page == .lectures { return recordings.dumpLines() }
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
            if let b = v as? SlotBlock { lines.append("[class] \(b.accessibilityLabel() ?? "")"); return }
            v.subviews.forEach(walk)
        }
        walk(pages[page]!.column)
        return lines
    }

    /// Picture of the page on screen, without walking every other page.
    func uitestSnapshot(image: URL) {
        window.appearance = NSAppearance(named: .aqua)
        let host = uitestPage.inSettings ? settingsWindow.window : window
        host.appearance = NSAppearance(named: .aqua)
        let view: NSView = uitestPage == .lectures ? recordings : (pages[uitestPage]!.scroll.documentView ?? host.contentView!)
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
        dumpWindowImage(host, windowURL)
    }
}

/// What a class is called in the window: its own name, or the course code when it has none.
func slotName(_ slot: ClassSlot) -> String {
    slot.className.isEmpty ? slot.course : slot.className
}

/// When a class is, the way someone would say it: "On now, since 14:00", "Today 16:10", "Tomorrow 09:00", "Thu 10:00",
/// or with the date once it is over or a week away. today: leave out "Today", for a list that is already about today.
func slotWhen(_ slot: ClassSlot, now: Date = Date(), today: Bool = false) -> String {
    let cal = Calendar.current
    let time = stamp(slot.start, "HH:mm")
    let days = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: slot.start)).day ?? 0
    switch days {
    case 0 where slot.start <= now && !slotEnded(slot, now: now): return "On now, since \(time)"
    case 0: return today ? time : "Today \(time)"
    case 1: return "Tomorrow \(time)"
    case 2...6: return stamp(slot.start, "EEE HH:mm")
    default: return stamp(slot.start, "EEE MMM d, HH:mm")
    }
}

/// A class in one line under its name: "Today 16:10 · PHYS110 lecture · Hall 1130".
func slotLine(_ slot: ClassSlot, now: Date = Date(), today: Bool = false) -> String {
    let what: String
    if slot.isEvent { what = "" }
    else if slotName(slot) == slot.course { what = slot.kind.capitalized }   // the code is the name already
    else { what = [slot.course, slot.kind].filter { !$0.isEmpty }.joined(separator: " ") }
    return [slotWhen(slot, now: now, today: today), what, slot.room].filter { !$0.isEmpty }.joined(separator: " · ")
}

/// One day of the Missed calendar: the number, an orange dot when a class was missed, a ring around today, and a
/// filled circle on the chosen day.
final class MonthDayButton: NSButton {
    let missed: Bool
    private let today: Bool
    private let selected: Bool

    init(day: Int, missed: Bool, today: Bool, selected: Bool, target: AnyObject?, action: Selector?) {
        self.missed = missed
        self.today = today
        self.selected = selected
        super.init(frame: .zero)
        title = "\(day)"
        isBordered = false
        self.target = target
        self.action = action
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        heightAnchor.constraint(equalToConstant: 32).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        let circle = NSRect(x: bounds.midX - 13, y: bounds.midY - 13, width: 26, height: 26)
        if selected {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(ovalIn: circle).fill()
        } else if today {
            NSColor.controlAccentColor.setStroke()
            NSBezierPath(ovalIn: circle.insetBy(dx: 0.5, dy: 0.5)).stroke()
        }
        let color: NSColor = selected ? .white : !isEnabled ? .tertiaryLabelColor : .labelColor
        let text = NSAttributedString(string: title, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: missed || today || selected ? .semibold : .regular),
            .foregroundColor: color,
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2 - (missed ? 1.5 : 0)))
        if missed {
            (selected ? NSColor.white : NSColor.systemOrange).setFill()
            let bottom = isFlipped ? circle.maxY - 6 : circle.minY + 2
            NSBezierPath(ovalIn: NSRect(x: bounds.midX - 2, y: bottom, width: 4, height: 4)).fill()
        }
    }
}

extension StatusWindow: NSPopoverDelegate {
    func popoverDidClose(_: Notification) {
        guard scheduleWaits else { return }
        scheduleWaits = false
        if current == .schedule { fillSchedule() }
    }
}

/// The dashed area that takes a dropped file: a recording, a timetable, or another app's export.
final class DropZone: DropView {
    private var hovering = false

    init(_ title: String, hint: String, onDrop: @escaping (URL) -> Void) {
        super.init(frame: .zero)
        self.onDrop = onDrop
        let icon = NSImageView(image: NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil)!
            .withSymbolConfiguration(.init(pointSize: 18, weight: .regular))!)
        icon.contentTintColor = .secondaryLabelColor
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let row = hstack([icon, textColumn([label(title, weight: .medium), wrappingLabel(hint, size: 11, color: .secondaryLabelColor)])], spacing: 12)
        row.distribution = .fill
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 24),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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

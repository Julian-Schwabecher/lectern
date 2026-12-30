// Settings: a window of its own (⌘,), with a toolbar button for each pane, as Mail and Xcode have it.
// The panes are the same pages the main window builds. They opened from its sidebar before, next to the lectures.
import Cocoa

final class SettingsWindow: NSObject, NSWindowDelegate, NSToolbarDelegate {
    let window: NSWindow
    private let scrolls: [Page: NSScrollView]
    private let holder = DropView()
    private(set) var current: Page
    /// A pane came on screen and wants its values.
    var onSelect: (Page) -> Void = { _ in }
    var onDrop: (URL) -> Void = { _ in }
    var onLeaveAccount: () -> Void = {}
    private static let paneKey = "settingsPane"

    init(_ scrolls: [Page: NSScrollView]) {
        self.scrolls = scrolls
        // Opens on the pane it was closed on.
        current = Page.settings.first { $0.title == UserDefaults.standard.string(forKey: Self.paneKey) } ?? .general
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 620),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentMinSize = NSSize(width: 620, height: 360)
        window.contentMaxSize = NSSize(width: 860, height: CGFloat.greatestFiniteMagnitude)
        window.toolbarStyle = .preference
        window.autorecalculatesKeyViewLoop = true
        window.collectionBehavior = [.fullScreenNone]
        // Settings are looked at and closed again, so there is nothing to put in the Dock or to fill the screen with.
        window.standardWindowButton(.miniaturizeButton)?.isEnabled = false
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        holder.onDrop = { [weak self] url in self?.onDrop(url) }
        window.contentView = holder
        let toolbar = NSToolbar(identifier: "LecternSettings")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.center()
        window.setFrameAutosaveName("LecternSettings")
        select(current)
        NotificationCenter.default.addObserver(forName: AccountController.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncPanes() }
        }
    }

    /// Account comes and goes with its server.
    private func syncPanes() {
        guard let toolbar = window.toolbar else { return }
        let id = NSToolbarItem.Identifier(Page.account.title), at = toolbar.items.firstIndex { $0.itemIdentifier == id }
        if accountShown, at == nil { toolbar.insertItem(withItemIdentifier: id, at: toolbar.items.count) }
        if !accountShown, let at {
            if current == .account { select(.general) }
            toolbar.removeItem(at: at)
        }
    }

    func select(_ page: Page) {
        guard let scroll = scrolls[page] else { return }
        if current == .account, page != .account { onLeaveAccount() }
        current = page
        window.title = page.title
        window.toolbar?.selectedItemIdentifier = .init(page.title)
        holder.subviews.forEach { $0.removeFromSuperview() }
        scroll.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: holder.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
        ])
        onSelect(page)
        window.makeFirstResponder(nil)   // not the first text field of the pane
    }

    func show(_ page: Page?) {
        // Someone typing in a field keeps it. A window that opens gives the keyboard to its first field on its own, and
        // Integrations is not redrawn while one has it, so a dropped export would not show up.
        let typing = window.isVisible && window.firstResponder is NSText && (page == nil || page == current)
        if let page, page != current { select(page) } else { onSelect(current) }
        UserDefaults.standard.set(current.title, forKey: Self.paneKey)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        if !typing { window.makeFirstResponder(nil) }
    }

    // The shortcut box listens while it has the keyboard, and the global shortcut is off until it stops.
    func windowWillClose(_: Notification) { window.makeFirstResponder(nil); onLeaveAccount() }
    func windowDidResignKey(_: Notification) {
        if let box = window.firstResponder as? HotkeyRecorderButton, box.recording { window.makeFirstResponder(nil) }
    }

    @objc private func paneClicked(_ sender: NSToolbarItem) {
        guard let page = Page.settings.first(where: { $0.title == sender.itemIdentifier.rawValue }) else { return }
        select(page)
        UserDefaults.standard.set(page.title, forKey: Self.paneKey)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Page.settings.map { .init($0.title) } }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }
    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let page = Page.settings.first(where: { $0.title == id.rawValue }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = page.title
        item.image = NSImage(systemSymbolName: page.symbol, accessibilityDescription: page.title)
        item.target = self
        item.action = #selector(paneClicked(_:))
        return item
    }
}

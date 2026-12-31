// The app icon in other colours. Settings has a picker, closed until it is opened: every colour in
// app/icon/palettes.tsv, each drawn on a light and on a dark tile (app/icon/tiles, made by app/icon/make_icon.sh).
//
// The choice is set with NSApp.applicationIconImage, so it shows where macOS asks the running app for
// its icon: the Dock, the app switcher, the About panel and alerts. Finder and Launchpad read the icon
// file in the app bundle, so they keep the Amber one. Replacing that file, or giving the bundle a custom
// icon, would change a signed app on disk: the signature the microphone permission and the updater rely on.
//
// The Dock draws an image an app sets as it is given, without the tile mask and glass edge it puts on
// the bundle's icon. So the drawings come in two sets, each already the finished icon of its macOS:
// tiles/11 for macOS 11 to 15 and tiles/26 for macOS 26 and later.
import Cocoa
import ImageIO

/// One colour of the icon. `id` names its drawings (teal-light.png, teal-dark.png) and is what is saved.
struct IconPalette: Equatable {
    let id: String
    let name: String
}

/// Which drawing of the chosen colour to show. `auto` goes dark when macOS shows its own icons dark.
enum IconLook: String, CaseIterable {
    case auto, light, dark
    var title: String {
        switch self {
        case .auto: return "Automatic"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}

/// How macOS draws app icons right now. recoloured: its Clear and Tinted styles, which take the colour out of every icon.
enum SystemIcons: String {
    case light, dark, recoloured
}

enum AppIcon {
    static let paletteKey = "appIconColour"
    static let lookKey = "appIconLook"
    /// Posted after the icon was set again: the choice changed, or macOS changed its icon style or appearance.
    static let didChange = Notification.Name("LecternAppIconDidChange")

    private static let folder = (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appendingPathComponent("Icons")
    /// Where the choice is saved: the app's preferences. The self-test swaps in a dictionary, and says what macOS shows.
    private static var read: (String) -> String? = { UserDefaults.standard.string(forKey: $0) }
    private static var write: (String, String) -> Void = { UserDefaults.standard.set($1, forKey: $0) }
    private static var systemForTest: SystemIcons?
    /// What the Dock was last given: "teal-dark", or "bundle icon".
    private(set) static var shown = "bundle icon"

    /// The colours, in the picker's order. The first is the icon in the app bundle.
    static let palettes: [IconPalette] = {
        let text = (try? String(contentsOf: folder.appendingPathComponent("palettes.tsv"), encoding: .utf8)) ?? ""
        let rows: [IconPalette] = text.split(separator: "\n").compactMap { line in
            if line.hasPrefix("#") { return nil }
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            return fields.count >= 2 ? IconPalette(id: String(fields[0]), name: String(fields[1])) : nil
        }
        return rows.isEmpty ? [IconPalette(id: "amber", name: "Amber")] : rows
    }()

    static var shipped: IconPalette { palettes[0] }

    static var palette: IconPalette {
        get {
            let id = read(paletteKey)
            return palettes.first { $0.id == id } ?? shipped
        }
        set {
            write(paletteKey, newValue.id)
            refresh()
        }
    }

    static var look: IconLook {
        get { IconLook(rawValue: read(lookKey) ?? "") ?? .auto }
        set {
            write(lookKey, newValue.rawValue)
            refresh()
        }
    }

    /// macOS 26 has an icon style of its own (System Settings › Appearance › Icon & widget style), apart from
    /// Light and Dark Mode. Before that, icons were the same in both modes.
    static var hasIconStyles: Bool {
        if #available(macOS 26, *) { return true }
        return false
    }

    /// The looks the picker offers. Automatic follows the icon style, so it is offered where there is one.
    static var looks: [IconLook] { hasIconStyles ? [.auto, .light, .dark] : [.light, .dark] }

    /// How macOS draws icons, from its icon style setting. `style` is AppleIconAppearanceTheme: not set (Default)
    /// or RegularLight, RegularDark, RegularAutomatic, and the same three for Clear and for Tinted.
    static func systemIcons(style: String?, darkMode: Bool, hasIconStyles: Bool) -> SystemIcons {
        guard hasIconStyles, let style else { return .light }
        if style.hasPrefix("Clear") || style.hasPrefix("Tinted") { return .recoloured }
        if style.hasSuffix("Dark") { return .dark }
        if style.hasSuffix("Automatic") { return darkMode ? .dark : .light }
        return .light
    }

    static var systemIcons: SystemIcons {
        if let systemForTest { return systemForTest }
        let darkMode = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return systemIcons(style: UserDefaults.standard.string(forKey: "AppleIconAppearanceTheme"),
                           darkMode: darkMode, hasIconStyles: hasIconStyles)
    }

    /// Whether the chosen colour is drawn on the dark tile.
    static func isDark(_ look: IconLook, system: SystemIcons) -> Bool {
        switch look {
        case .light: return false
        case .dark: return true
        case .auto: return system == .dark
        }
    }

    /// The drawing to give the Dock, or nil to leave it the icon in the app bundle. That is the case for the
    /// shipped colour on a light tile, which is that icon, and for Clear and Tinted: macOS can only take the
    /// colour out of the bundle's icon, and one coloured icon in a row of clear ones would be a mistake.
    static func drawing(palette: IconPalette, look: IconLook, system: SystemIcons) -> (palette: IconPalette, dark: Bool)? {
        if system == .recoloured { return nil }
        let dark = isDark(look, system: system)
        if palette == shipped && !dark { return nil }
        return (palette, dark)
    }

    private static func url(_ palette: IconPalette, dark: Bool) -> URL {
        folder.appendingPathComponent(hasIconStyles ? "26" : "11")
            .appendingPathComponent("\(palette.id)-\(dark ? "dark" : "light").png")
    }

    static func image(_ palette: IconPalette, dark: Bool) -> NSImage? {
        NSImage(contentsOf: url(palette, dark: dark))
    }

    /// A small copy for the picker, so nine full-size drawings are not kept in memory for it.
    /// Kept, because the picker asks for all of them each time Settings changes page and every 15 seconds while it is open.
    static func thumbnail(_ palette: IconPalette, dark: Bool, pixels: Int = 160) -> NSImage? {
        let key = "\(palette.id) \(dark) \(pixels)"
        if let kept = thumbnails[key] { return kept }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceThumbnailMaxPixelSize: pixels]
        guard let source = CGImageSourceCreateWithURL(url(palette, dark: dark) as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let made = NSImage(cgImage: image, size: NSSize(width: pixels / 2, height: pixels / 2))
        thumbnails[key] = made
        return made
    }
    private static var thumbnails: [String: NSImage] = [:]

    /// The choice and what macOS shows, as last applied: nothing is redone while they stay the same.
    private static var applied: String?

    /// Set the Dock icon from the saved choice and what macOS shows now, and tell the picker.
    private static func refresh() {
        let palette = palette, look = look, system = systemIcons
        let state = "\(palette.id) \(look.rawValue) \(system.rawValue)"
        if state == applied { return }
        applied = state
        if let choice = drawing(palette: palette, look: look, system: system), let picture = image(choice.palette, dark: choice.dark) {
            NSApp.applicationIconImage = picture
            shown = "\(choice.palette.id)-\(choice.dark ? "dark" : "light")"
        } else {
            NSApp.applicationIconImage = nil
            shown = "bundle icon"
        }
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    private static var watchers: [Any] = []

    /// Apply the saved colour again after a factory reset, even when the Dock already shows that drawing.
    static func reload() {
        applied = nil
        refresh()
    }

    /// Set the icon at launch and keep it in step with macOS: Light and Dark Mode, and the icon style.
    static func start() {
        refresh()
        watchers.append(NSApp.observe(\.effectiveAppearance) { _, _ in DispatchQueue.main.async { refresh() } })
        watchers.append(UserDefaults.standard.observe(\.AppleIconAppearanceTheme) { _, _ in DispatchQueue.main.async { refresh() } })
        // In case macOS does not report a change of the icon style to other apps: look again when Lectern comes forward.
        watchers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                               object: nil, queue: .main) { _ in refresh() })
    }

    /// The picker's card laid out off screen at a width: a picture of it, and how many rows the colours take.
    private static func picture(width: CGFloat, to url: URL) -> Int {
        let picker = AppIconPicker()
        picker.setOpen(true)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 400), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        window.appearance = NSAppearance(named: .aqua)
        let host = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 400))
        window.contentView = host
        host.addSubview(picker.card)
        NSLayoutConstraint.activate([
            picker.card.topAnchor.constraint(equalTo: host.topAnchor),
            picker.card.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            picker.card.widthAnchor.constraint(equalToConstant: width),
        ])
        for _ in 0..<3 { host.layoutSubtreeIfNeeded() }   // the grid sets its height from its width, then the card follows
        let card = picker.card
        if card.bounds.width > 1, card.bounds.height > 1, let rep = card.bitmapImageRepForCachingDisplay(in: card.bounds) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
                NSColor.windowBackgroundColor.setFill()
                card.bounds.fill()
            }
            NSGraphicsContext.restoreGraphicsState()
            card.cacheDisplay(in: card.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
        return picker.rows
    }

    /// `--selftest-icons <folder>`: icons.txt lists every colour with the size of its two drawings as loaded from
    /// the app bundle, then what the Dock is given for a few choices and icon styles, then clicks in the picker,
    /// then the picker at the card's widest and narrowest (with pictures). The clicks save to a dictionary,
    /// so the choice on this Mac is neither read nor changed.
    static func selftest(_ out: URL) {
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        var lines: [String] = []
        for p in palettes {
            let sizes = [false, true].map { dark -> String in
                guard let rep = image(p, dark: dark)?.representations.first else { return "missing" }
                return "\(rep.pixelsWide)x\(rep.pixelsHigh)"
            }
            lines.append("\(p.id)\t\(p.name)\tlight \(sizes[0])\tdark \(sizes[1])\tthumbnail \(thumbnail(p, dark: false) == nil ? "missing" : "ok")")
        }
        func dock(_ id: String, _ look: IconLook, style: String?, darkMode: Bool, hasIconStyles: Bool = true) -> String {
            let system = systemIcons(style: style, darkMode: darkMode, hasIconStyles: hasIconStyles)
            guard let p = palettes.first(where: { $0.id == id }) else { return "no such colour" }
            guard let d = drawing(palette: p, look: look, system: system) else { return "bundle icon" }
            return "\(d.palette.id)-\(d.dark ? "dark" : "light")"
        }
        let first = shipped.id
        let other = palettes.count > 1 ? palettes[1].id : first
        lines += [
            "shipped colour, Automatic, Default style in Dark Mode: \(dock(first, .auto, style: nil, darkMode: true))",
            "shipped colour, Automatic, Dark style: \(dock(first, .auto, style: "RegularDark", darkMode: false))",
            "shipped colour, Automatic, Auto style in Dark Mode: \(dock(first, .auto, style: "RegularAutomatic", darkMode: true))",
            "shipped colour, Automatic, Auto style in Light Mode: \(dock(first, .auto, style: "RegularAutomatic", darkMode: false))",
            "shipped colour, Dark, Default style: \(dock(first, .dark, style: nil, darkMode: false))",
            "other colour, Automatic, Default style: \(dock(other, .auto, style: nil, darkMode: true))",
            "other colour, Light, Dark style: \(dock(other, .light, style: "RegularDark", darkMode: true))",
            "other colour, Dark, Tinted style: \(dock(other, .dark, style: "TintedDark", darkMode: true))",
            "other colour, Dark, Clear style: \(dock(other, .dark, style: "ClearAutomatic", darkMode: false))",
            "other colour, Automatic, Dark Mode before macOS 26: \(dock(other, .auto, style: nil, darkMode: true, hasIconStyles: false))",
        ]
        // Clicks: a colour, then Dark, then back to the shipped colour on Light.
        var scratch: [String: String] = [:]
        read = { scratch[$0] }
        write = { scratch[$0] = $1 }
        systemForTest = .light
        let picker = AppIconPicker()
        picker.click(other)
        lines.append("click \(other): saved \(palette.id), ring on \(picker.ringed), Dock given \(shown)")
        picker.choose(.dark)
        lines.append("then Dark: saved \(look.rawValue), tiles \(picker.tilesAreDark ? "dark" : "light"), Dock given \(shown)")
        picker.click(first)
        picker.choose(.light)
        lines.append("then \(first) and Light: ring on \(picker.ringed), Dock given \(shown)")
        picker.click(palettes[palettes.count - 1].id)   // the last colour on a light tile, for the pictures
        // The card is 640 wide at most; 396 is the window at its narrowest beside the widest sidebar.
        for width in [640, 396] {
            let rows = picture(width: CGFloat(width), to: out.appendingPathComponent("picker-\(width).png"))
            lines.append("picker \(width) wide: \(palettes.count) colours in \(rows) \(rows == 1 ? "row" : "rows")")
        }
        try? lines.joined(separator: "\n").write(to: out.appendingPathComponent("icons.txt"), atomically: true, encoding: .utf8)
    }
}

private extension UserDefaults {
    /// macOS's icon style, readable in every app's defaults. Named as the key so it can be observed.
    @objc dynamic var AppleIconAppearanceTheme: String? { string(forKey: "AppleIconAppearanceTheme") }
}

/// One colour in the picker: its icon with the name under it, and a ring round the icon in use.
final class IconSwatch: NSButton {
    let palette: IconPalette
    var picture: NSImage? { didSet { needsDisplay = true } }
    var chosen = false {
        didSet {
            needsDisplay = true
            setAccessibilityValue(chosen ? "selected" : "")
        }
    }
    private static let iconSide: CGFloat = 56
    private static let nameHeight: CGFloat = 15
    static let height = iconSide + 2 + nameHeight

    init(_ palette: IconPalette, target: AnyObject?, action: Selector?) {
        self.palette = palette
        super.init(frame: .zero)
        title = palette.name
        self.target = target
        self.action = action
        isBordered = false
        setButtonType(.momentaryChange)
        setAccessibilityLabel("\(palette.name) icon")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let side = max(16, min(Self.iconSide, bounds.width - 2))
        let icon = NSRect(x: (bounds.width - side) / 2, y: Self.iconSide - side, width: side, height: side)
        picture?.draw(in: icon, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
        if chosen {
            // The tile is 824 of the drawing's 1024, with corners of radius 214 (macOS 26) or 185.
            let tile = icon.insetBy(dx: side * 100 / 1024, dy: side * 100 / 1024)
            let radius = side * (AppIcon.hasIconStyles ? 214 : 185.4) / 1024
            let ring = NSBezierPath(roundedRect: tile.insetBy(dx: -3, dy: -3), xRadius: radius + 3, yRadius: radius + 3)
            ring.lineWidth = 2
            NSColor.controlAccentColor.setStroke()
            ring.stroke()
        }
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        style.allowsDefaultTighteningForTruncation = true
        let name = NSAttributedString(string: palette.name, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: chosen ? .semibold : .regular),
            .foregroundColor: chosen ? NSColor.labelColor : NSColor.secondaryLabelColor,
            .paragraphStyle: style,
        ])
        name.draw(in: NSRect(x: 0, y: Self.iconSide + 2, width: bounds.width, height: Self.nameHeight))
    }
}

/// The swatches side by side, each an equal share of the width. When that share would be too narrow for a
/// name (the window at its narrowest), they take two rows.
final class IconSwatchGrid: NSView {
    private let swatches: [IconSwatch]
    private var height: NSLayoutConstraint!
    private static let narrowest: CGFloat = 54
    private static let rowGap: CGFloat = 10

    init(_ swatches: [IconSwatch]) {
        self.swatches = swatches
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        swatches.forEach(addSubview)
        height = heightAnchor.constraint(equalToConstant: IconSwatch.height)
        height.isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let count = swatches.count
        guard count > 0, bounds.width > 0 else { return }
        let columns = bounds.width / CGFloat(count) >= Self.narrowest ? count : (count + 1) / 2
        let rows = (count + columns - 1) / columns
        let cell = bounds.width / CGFloat(columns)
        for (i, swatch) in swatches.enumerated() {
            swatch.frame = NSRect(x: (CGFloat(i % columns) * cell).rounded(), y: CGFloat(i / columns) * (IconSwatch.height + Self.rowGap),
                                  width: cell.rounded(), height: IconSwatch.height)
        }
        let needed = CGFloat(rows) * IconSwatch.height + CGFloat(rows - 1) * Self.rowGap
        if height.constant != needed { height.constant = needed }
    }
}

/// The closed App icon card: the colour in use, and a chevron to open the rest.
final class IconPickerHeader: NSButton {
    var picture: NSImage? { didSet { needsDisplay = true } }
    var colourName = "" { didSet { toolTip = colourName; needsDisplay = true } }
    var lookName = "" { didSet { needsDisplay = true } }
    var open = false {
        didSet {
            needsDisplay = true
            setAccessibilityValue(open ? "expanded" : "collapsed")
        }
    }
    private static let iconSide: CGFloat = 28

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        setAccessibilityLabel("App icon")
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 36).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let side = Self.iconSide
        let icon = NSRect(x: 0, y: (bounds.height - side) / 2, width: side, height: side)
        picture?.draw(in: icon, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
        let chevron = NSImage(systemSymbolName: open ? "chevron.down" : "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold)
                .applying(.init(paletteColors: [.secondaryLabelColor])))
        let chevronSide: CGFloat = 12
        let chevronRect = NSRect(x: bounds.width - chevronSide, y: (bounds.height - chevronSide) / 2, width: chevronSide, height: chevronSide)
        chevron?.draw(in: chevronRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        let textX = side + 10
        let textW = max(0, chevronRect.minX - 8 - textX)
        let name = NSAttributedString(string: colourName, attributes: [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: NSColor.labelColor,
        ])
        let look = NSAttributedString(string: lookName, attributes: [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
        name.draw(in: NSRect(x: textX, y: 2, width: textW, height: 16))
        look.draw(in: NSRect(x: textX, y: 18, width: textW, height: 14))
    }
}

/// Settings' "App icon" card: closed to the colour in use, and open to the colours and Automatic, Light or Dark.
final class AppIconPicker: NSObject {
    let card = CardView()
    let footnote = wrappingLabel(" ", size: 11, color: .secondaryLabelColor)
    private var swatches: [IconSwatch] = []
    private let lookPopup = NSPopUpButton()
    private let header = IconPickerHeader()
    private var grid: IconSwatchGrid!
    private var appearanceRow: NSView!
    /// Closed until the header is clicked, so Settings is not taken up by nine icons.
    private(set) var open = false

    override init() {
        super.init()
        swatches = AppIcon.palettes.map { IconSwatch($0, target: self, action: #selector(pick(_:))) }
        grid = IconSwatchGrid(swatches)
        header.target = self
        header.action = #selector(toggle)

        lookPopup.addItems(withTitles: AppIcon.looks.map(\.title))
        lookPopup.target = self
        lookPopup.action = #selector(pickLook)
        if #available(macOS 26, *) { lookPopup.bezelStyle = .glass; lookPopup.borderShape = .capsule }
        appearanceRow = formRow("Appearance", subtitle: AppIcon.hasIconStyles ? "Automatic follows the icon style in System Settings › Appearance." : nil,
                                icon: IconTile("circle.lefthalf.filled", color: .systemGray), accessory: lookPopup)

        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: AppIcon.didChange, object: nil)
        rebuild()
        sync()
    }

    /// Open or close the colours and Appearance. Settings starts closed.
    func setOpen(_ open: Bool) {
        guard self.open != open else { return }
        self.open = open
        rebuild()
        sync()
    }

    private func rebuild() {
        card.removeAllRows()
        header.open = open
        card.add(header, vertical: 8, minHeight: 44)
        if open {
            card.add(grid, vertical: 12)
            card.add(appearanceRow, separatorInset: 48)
        }
    }

    @objc private func toggle() { setOpen(!open) }

    /// How many rows the colours take at the card's width.
    var rows: Int { Set(swatches.map { $0.frame.minY }).count }
    /// For the self-test: the colours with a ring, whether the tiles are the dark ones, and clicks.
    var ringed: String { swatches.filter(\.chosen).map(\.palette.id).joined(separator: ",") }
    private(set) var tilesAreDark = false
    func click(_ id: String) { swatches.first { $0.palette.id == id }?.performClick(nil) }
    func choose(_ look: IconLook) {
        lookPopup.selectItem(withTitle: look.title)
        pickLook()
    }

    @objc private func pick(_ sender: IconSwatch) { AppIcon.palette = sender.palette }

    @objc private func pickLook() {
        let looks = AppIcon.looks
        guard looks.indices.contains(lookPopup.indexOfSelectedItem) else { return }
        AppIcon.look = looks[lookPopup.indexOfSelectedItem]
    }

    @objc private func changed() { sync() }

    /// Show the saved choice: the ring, the tiles light or dark as the Dock has them, and the popup.
    func sync() {
        let system = AppIcon.systemIcons
        let look = AppIcon.look
        let dark = AppIcon.isDark(look, system: system)
        let palette = AppIcon.palette
        tilesAreDark = dark
        for s in swatches {
            s.picture = AppIcon.thumbnail(s.palette, dark: dark)
            s.chosen = s.palette == palette
        }
        // Before macOS 26 there is no Automatic, and a choice never made counts as Light.
        lookPopup.selectItem(at: AppIcon.looks.firstIndex(of: look) ?? 0)
        header.picture = AppIcon.thumbnail(palette, dark: dark, pixels: 80)
        header.colourName = palette.name
        header.lookName = look.title
        header.open = open
        footnote.stringValue = system == .recoloured
            ? "macOS is set to Clear or Tinted icons, which take the colour out of every app's icon, so the Dock shows Lectern that way too. The colour chosen here shows with the Default and Dark icon styles."
            : "Shows in the Dock and the app switcher while Lectern is open. Finder and Launchpad keep the \(AppIcon.shipped.name) icon."
    }
}

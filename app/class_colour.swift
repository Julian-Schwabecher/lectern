// Every class has one colour, and it is the same wherever the class shows up: the sidebar, the lecture list, Today and
// the week. The first time a class is seen it takes a colour no other class has. Right-click it in the sidebar to change it.
// Lists and menus show the colour as a dot, or as an icon in that colour once one was picked in the same menu.
// Red is left out (it means recording) and so is orange (something to look at), so a class never looks like a warning.
import Cocoa

struct ClassColour {
    let name: String
    let light: UInt32
    let dark: UInt32
    var color: NSColor { textShade(light: light, dark: dark) }
}

enum ClassColours {
    static let palette: [ClassColour] = [
        .init(name: "Blue", light: 0x2574DB, dark: 0x5AA2FF),
        .init(name: "Green", light: 0x2A8F50, dark: 0x4CC57C),
        .init(name: "Purple", light: 0x8450CF, dark: 0xB48CFF),
        .init(name: "Teal", light: 0x138A94, dark: 0x3FC4CF),
        .init(name: "Pink", light: 0xCB3F80, dark: 0xFF7DB4),
        .init(name: "Gold", light: 0x9A7400, dark: 0xE2B93B),
        .init(name: "Indigo", light: 0x4C55C9, dark: 0x8D96FF),
        .init(name: "Brown", light: 0x8F6239, dark: 0xD0A077),
        .init(name: "Graphite", light: 0x5B6675, dark: 0xA3AFBF),
    ]
    private static let key = "classColours"
    /// Read once: a list asks for every row's colour each time it draws.
    private static var saved: [String: Int] = (UserDefaults.standard.dictionary(forKey: key) as? [String: Int]) ?? [:]
    /// A self-test gives out colours and icons too, but never writes them into the user's settings.
    static let keeps = !CommandLine.arguments.contains { $0.hasPrefix("--selftest") || $0.hasPrefix("--uitest") }

    /// Which palette entry a class has. An unknown class takes the least used one, the first of those in palette order.
    static func index(_ cls: String) -> Int {
        if let i = saved[cls], palette.indices.contains(i) { return i }
        var uses = [Int](repeating: 0, count: palette.count)
        for i in saved.values where uses.indices.contains(i) { uses[i] += 1 }
        let i = uses.firstIndex(of: uses.min()!)!
        set(cls, i)
        return i
    }

    static func set(_ cls: String, _ index: Int) {
        saved[cls] = index
        if keeps { UserDefaults.standard.set(saved, forKey: key) }
    }

    /// Factory reset: forget what was read, or the next colour given out would save the old ones again.
    static func reset() { saved = [:] }

    /// Give every class a colour in list order, so the first classes get the first colours whatever page opens first.
    static func assign(_ classes: [String]) { classes.forEach { _ = index($0) } }

    static func color(_ cls: String) -> NSColor {
        cls.isEmpty ? .tertiaryLabelColor : palette[index(cls)].color
    }
}

struct ClassIcon {
    let name: String
    let symbol: String
}

/// The icon a class shows in place of its dot. A class without one keeps the dot.
enum ClassIcons {
    /// By subject; the menu draws a line between the groups. Every symbol is in macOS 14, the oldest Lectern runs on.
    static let groups: [[ClassIcon]] = [
        [.init(name: "Function", symbol: "function"),
         .init(name: "Square Root", symbol: "x.squareroot"),
         .init(name: "Sum", symbol: "sum"),
         .init(name: "Chart", symbol: "chart.bar.fill")],
        [.init(name: "Atom", symbol: "atom"),
         .init(name: "Flask", symbol: "flask.fill"),
         .init(name: "Leaf", symbol: "leaf.fill"),
         .init(name: "Brain", symbol: "brain"),
         .init(name: "Stethoscope", symbol: "stethoscope"),
         .init(name: "Mountains", symbol: "mountain.2.fill"),
         .init(name: "Moon and Stars", symbol: "moon.stars.fill")],
        [.init(name: "Code", symbol: "chevron.left.forwardslash.chevron.right"),
         .init(name: "Chip", symbol: "cpu.fill"),
         .init(name: "Bolt", symbol: "bolt.fill"),
         .init(name: "Gear", symbol: "gearshape.fill"),
         .init(name: "Tools", symbol: "wrench.and.screwdriver.fill"),
         .init(name: "Ruler", symbol: "ruler.fill"),
         .init(name: "Cube", symbol: "cube.fill")],
        [.init(name: "Book", symbol: "book.fill"),
         .init(name: "Pencil", symbol: "pencil"),
         .init(name: "Speech Bubble", symbol: "quote.bubble.fill"),
         .init(name: "Globe", symbol: "globe"),
         .init(name: "Scroll", symbol: "scroll.fill"),
         .init(name: "Columns", symbol: "building.columns.fill"),
         .init(name: "People", symbol: "person.2.fill"),
         .init(name: "Briefcase", symbol: "briefcase.fill")],
        [.init(name: "Palette", symbol: "paintpalette.fill"),
         .init(name: "Music", symbol: "music.note"),
         .init(name: "Masks", symbol: "theatermasks.fill"),
         .init(name: "Runner", symbol: "figure.run"),
         .init(name: "Star", symbol: "star.fill")],
    ]
    private static let known = Set(groups.joined().map(\.symbol))
    private static let key = "classIcons"
    /// Class to symbol. One that this version does not offer counts as none.
    private static var saved: [String: String] = ((UserDefaults.standard.dictionary(forKey: key) as? [String: String]) ?? [:])
        .filter { known.contains($0.value) }

    static func symbol(_ cls: String) -> String? { saved[cls] }

    /// nil brings the dot back.
    static func set(_ cls: String, _ symbol: String?) {
        saved[cls] = symbol
        if ClassColours.keeps { UserDefaults.standard.set(saved, forKey: key) }
    }

    /// Self-test: symbols that this macOS cannot draw.
    static var missing: [String] {
        groups.joined().map(\.symbol).filter { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil }
    }

    /// Factory reset, as for the colours.
    static func reset() { saved = [:] }

    /// Once one class has an icon, the dots of the others get as much room, so that the names in a list stay in line.
    static var inUse: Bool { !saved.isEmpty }
}

/// What stands for a class in lists and menus: its dot, `size` across, or its icon, which is larger to be readable.
/// In the class's colour, or in white for a selected row, where that would be hard to see on the accent colour.
func classMark(_ cls: String, size: CGFloat = 9, white: Bool = false) -> NSImage {
    symbolMark(ClassIcons.symbol(cls), white ? .white : ClassColours.color(cls), dot: size, roomy: ClassIcons.inUse)
}

/// A symbol in one colour, or a dot when there is none. Roomy: the dot takes as much room as a symbol would.
func symbolMark(_ symbol: String?, _ color: NSColor, dot: CGFloat, roomy: Bool) -> NSImage {
    let side = symbol != nil || roomy ? dot + 6 : dot
    return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
        // Made here and not before, so that the colour is the one for the light or dark window it is drawn in.
        if let symbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: side, weight: .medium).applying(.init(paletteColors: [color]))) {
            let scale = min(rect.width / image.size.width, rect.height / image.size.height)
            let fit = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: NSRect(x: rect.midX - fit.width / 2, y: rect.midY - fit.height / 2, width: fit.width, height: fit.height))
        } else {
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: rect.midX - dot / 2, y: rect.midY - dot / 2, width: dot, height: dot)).fill()
        }
        return true
    }
}

extension NSMenuItem {
    /// macOS 27 leaves the pictures of a menu out, unless an item says that its own means something, as a class's dot or icon does.
    func keepImage() {
        #if compiler(>=6.4)   // comes with the SDK of macOS 27, and app/build.sh also works with that of 26
        if #available(macOS 27, *) { preferredImageVisibility = .visible }
        #endif
    }
}

/// The same colour as an upright bar at the start of a row, as Calendar marks an event.
final class ClassBar: NSView {
    private let cls: String
    init(_ cls: String, height: CGFloat = 30) {
        self.cls = cls
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 4).isActive = true
        heightAnchor.constraint(equalToConstant: height).isActive = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draw(_ dirtyRect: NSRect) {
        ClassColours.color(cls).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 2, yRadius: 2).fill()
    }
}

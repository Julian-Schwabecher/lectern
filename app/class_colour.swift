// Every class has one colour, and it is the same wherever the class shows up: the sidebar, the lecture list, Today and
// the week. The first time a class is seen it takes a colour no other class has. Right-click it in the sidebar to change it.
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
    /// A self-test gives out colours too, but never writes them into the user's settings.
    private static let keeps = !CommandLine.arguments.contains { $0.hasPrefix("--selftest") || $0.hasPrefix("--uitest") }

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

/// A class's colour as a small dot, for lists and menus.
func classDot(_ cls: String, size: CGFloat = 9) -> NSImage {
    let color = ClassColours.color(cls)
    return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
        color.setFill()
        NSBezierPath(ovalIn: rect).fill()
        return true
    }
}

extension NSMenuItem {
    /// macOS 27 leaves the pictures of a menu out, unless an item says that its own means something, as a class's dot does.
    func keepImage() {
        #if compiler(>=6.4)   // comes with the SDK of macOS 27, and app/build.sh also works with that of 26
        if #available(macOS 27, *) { preferredImageVisibility = .visible }
        #endif
    }
}

/// The dot of a selected row, where the colour itself would be hard to see on the accent colour.
func whiteDot(size: CGFloat) -> NSImage {
    NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
        NSColor.white.setFill()
        NSBezierPath(ovalIn: rect).fill()
        return true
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

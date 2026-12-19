// Menu bar preferences: whether Lectern is in the menu bar, the idle icon, the recording
// display, and which commands the status menu offers. Settings writes these; the status item reads them.
import Cocoa

enum MenuBarPref {
    static let showKey = "menuBarOn"
    static let iconKey = "menuBarIcon"
    static let dotKey = "menuBarDotOn"
    static let timeKey = "menuBarTimeOn"
    static let recordKey = "menuBarItemRecord"
    static let systemAudioKey = "menuBarItemSystemAudio"
    static let classKey = "menuBarItemClass"
    static let oneOffKey = "menuBarItemOneOff"
    static let marksKey = "menuBarItemMarks"
    static let problemKey = "menuBarItemProblem"
    static let openKey = "menuBarItemOpen"
    static let quitKey = "menuBarItemQuit"

    static let defaults: [String: Any] = [
        showKey: true, iconKey: "mic", dotKey: true, timeKey: true,
        recordKey: true, systemAudioKey: true, classKey: true, oneOffKey: true,
        marksKey: true, problemKey: true, openKey: true, quitKey: true,
    ]

    /// Idle icons Settings offers. `app` is the Lectern icon; the rest are SF Symbols.
    static let icons: [(id: String, title: String)] = [
        ("mic", "Microphone"),
        ("mic.fill", "Filled microphone"),
        ("waveform", "Waveform"),
        ("record.circle", "Record circle"),
        ("graduationcap", "Graduation cap"),
        ("book.closed", "Book"),
        ("app", "App icon"),
    ]

    static let items: [(key: String, title: String, subtitle: String)] = [
        (recordKey, "Record", "Start the microphone. The name comes from the class on now, or from what was said."),
        (systemAudioKey, "Record system audio", "Record one app, such as a browser or a call."),
        (classKey, "Record for class", "One click, named after a class on the schedule."),
        (oneOffKey, "One-off recording", "Start at once. Kept out of the course folders, and named from what was said."),
        (marksKey, "Marks while recording", "Didn't follow, This matters, and Deadline."),
        (problemKey, "Problem warning", "A ⚠ item when something needs seeing."),
        (openKey, "Open Lectern", "Opens the app window."),
        (quitKey, "Quit", "Quits Lectern from the menu bar."),
    ]

    static func on(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: key) }

    static var iconID: String {
        let id = UserDefaults.standard.string(forKey: iconKey) ?? "mic"
        return icons.contains(where: { $0.id == id }) ? id : "mic"
    }

    /// The idle menu bar image. Template symbols follow the menu bar; the app icon keeps its colours.
    static func idleImage(label: String) -> NSImage? {
        if iconID == "app" {
            let picture = (NSApp.applicationIconImage ?? NSImage(named: NSImage.applicationIconName))?.copy() as? NSImage
            picture?.size = NSSize(width: 18, height: 18)
            picture?.isTemplate = false
            picture?.accessibilityDescription = label
            return picture
        }
        let symbol = NSImage(systemSymbolName: iconID, accessibilityDescription: label)
        symbol?.isTemplate = true
        return symbol
    }
}

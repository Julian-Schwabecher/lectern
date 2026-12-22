// A global shortcut that starts a microphone recording, even while another app is in front.
// Settings records the keys; Carbon RegisterEventHotKey delivers them without Accessibility permission.
// File → Record stays ⌘R, and only works while Lectern is the front app. Default: no global hotkey.
import Carbon
import Cocoa

/// One shortcut: a virtual key code and the Cocoa modifier flags that go with it.
struct RecordHotKey: Equatable {
    var keyCode: UInt16
    var modifiers: NSEvent.ModifierFlags

    static let noneCode = -1

    var cocoaModifiers: NSEvent.ModifierFlags {
        modifiers.intersection([.command, .option, .control, .shift])
    }
}

enum HotkeyReject: String, Error {
    case modifierOnly = "Press a key with the modifiers, not a modifier alone."
    case noModifier = "Use Control, Option, or Command with the key. A bare key would steal typing."
}

enum HotkeyPref {
    static let codeKey = "recordHotKeyCode"
    static let modifiersKey = "recordHotKeyModifiers"

    static let defaults: [String: Any] = [
        codeKey: RecordHotKey.noneCode,
        modifiersKey: 0,
    ]

    /// The saved shortcut, or nil when none is set.
    static var stored: RecordHotKey? {
        let code = UserDefaults.standard.integer(forKey: codeKey)
        guard code >= 0, code <= Int(UInt16.max) else { return nil }
        let flags = NSEvent.ModifierFlags(rawValue: UInt(UserDefaults.standard.integer(forKey: modifiersKey)))
        let hotkey = RecordHotKey(keyCode: UInt16(code), modifiers: flags)
        return isAllowed(hotkey) ? hotkey : nil
    }

    static func save(_ hotkey: RecordHotKey?) {
        if let hotkey, isAllowed(hotkey) {
            UserDefaults.standard.set(Int(hotkey.keyCode), forKey: codeKey)
            UserDefaults.standard.set(Int(hotkey.cocoaModifiers.rawValue), forKey: modifiersKey)
        } else {
            UserDefaults.standard.set(RecordHotKey.noneCode, forKey: codeKey)
            UserDefaults.standard.set(0, forKey: modifiersKey)
        }
    }

    /// Control, Option, or Command is required. Shift may join them. A modifier alone is not a shortcut.
    static func isAllowed(_ hotkey: RecordHotKey) -> Bool {
        if isModifierKey(hotkey.keyCode) { return false }
        let flags = hotkey.cocoaModifiers
        return flags.contains(.command) || flags.contains(.option) || flags.contains(.control)
    }

    static func parse(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Result<RecordHotKey, HotkeyReject> {
        if isModifierKey(keyCode) { return .failure(.modifierOnly) }
        let hotkey = RecordHotKey(keyCode: keyCode, modifiers: modifiers)
        if !isAllowed(hotkey) { return .failure(.noModifier) }
        return .success(RecordHotKey(keyCode: keyCode, modifiers: hotkey.cocoaModifiers))
    }

    static func parse(_ event: NSEvent) -> Result<RecordHotKey, HotkeyReject> {
        parse(keyCode: event.keyCode, modifiers: event.modifierFlags)
    }

    static func isModifierKey(_ keyCode: UInt16) -> Bool {
        // Left/right Command, Shift, Option, Control, Caps Lock, and Fn.
        [54, 55, 56, 57, 58, 59, 60, 61, 62, 63].contains(keyCode)
    }

    /// macOS order: ⌃⌥⇧⌘, then the key. Empty when nothing is set.
    static func display(_ hotkey: RecordHotKey?) -> String {
        guard let hotkey else { return "None" }
        var s = ""
        let flags = hotkey.cocoaModifiers
        if flags.contains(.control) { s += "⌃" }
        if flags.contains(.option) { s += "⌥" }
        if flags.contains(.shift) { s += "⇧" }
        if flags.contains(.command) { s += "⌘" }
        return s + keyName(hotkey.keyCode)
    }

    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var carbon: UInt32 = 0
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
        if flags.contains(.option) { carbon |= UInt32(optionKey) }
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        return carbon
    }

    static func keyName(_ keyCode: UInt16) -> String {
        switch keyCode {
        case 36: return "↩"
        case 48: return "⇥"
        case 49: return "Space"
        case 51: return "⌫"
        case 53: return "⎋"
        case 76: return "⌤"
        case 117: return "⌦"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        case 115: return "↖"
        case 119: return "↘"
        case 116: return "⇞"
        case 121: return "⇟"
        case 122: return "F1"
        case 120: return "F2"
        case 99: return "F3"
        case 118: return "F4"
        case 96: return "F5"
        case 97: return "F6"
        case 98: return "F7"
        case 100: return "F8"
        case 101: return "F9"
        case 109: return "F10"
        case 103: return "F11"
        case 111: return "F12"
        case 105: return "F13"
        case 107: return "F14"
        case 113: return "F15"
        case 106: return "F16"
        case 64: return "F17"
        case 79: return "F18"
        case 80: return "F19"
        case 90: return "F20"
        default:
            if let ch = translatedCharacter(keyCode), !ch.isEmpty { return ch.uppercased() }
            return ansiName(keyCode) ?? "Key \(keyCode)"
        }
    }

    /// Layout-independent names for the ANSI letter and number keys, used when the layout cannot be read.
    private static func ansiName(_ keyCode: UInt16) -> String? {
        let names: [UInt16: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
            11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
            18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7",
            27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P",
            37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N",
            46: "M", 47: ".", 50: "`",
        ]
        return names[keyCode]
    }

    private static func translatedCharacter(_ keyCode: UInt16) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return data.withUnsafeBytes { buffer -> String? in
            guard let layout = buffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            var dead: UInt32 = 0
            var chars: [UniChar] = [0, 0, 0, 0]
            var length = 0
            let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0,
                                       UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                       &dead, chars.count, &length, &chars)
            guard status == noErr, length > 0 else { return nil }
            let text = String(utf16CodeUnits: chars, count: length)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
    }
}

/// Registers the saved shortcut with Carbon so it fires while Lectern is in the background.
final class RecordHotKeyCenter {
    static let shared = RecordHotKeyCenter()

    var onPress: () -> Void = {}
    private(set) var lastError: String?
    private(set) var registered: RecordHotKey?

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var paused = false
    private let signature: OSType = 0x4C54484B // 'LTHK'
    private let hotKeyID: UInt32 = 1

    private init() {}

    /// Apply the shortcut in UserDefaults. Used at launch and after Settings writes a new value.
    @discardableResult
    func applyFromDefaults() -> Bool { apply(HotkeyPref.stored) }

    /// Register `hotkey`, or unregister when it is nil. On failure the previous working shortcut stays registered.
    @discardableResult
    func apply(_ hotkey: RecordHotKey?) -> Bool {
        lastError = nil
        paused = false
        if hotkey == registered, hotKeyRef != nil || hotkey == nil { return true }
        let previous = registered
        unregister()
        guard let hotkey else { return true }
        guard HotkeyPref.isAllowed(hotkey) else {
            lastError = HotkeyReject.noModifier.rawValue
            _ = register(previous)
            return false
        }
        if register(hotkey) { return true }
        lastError = "That shortcut is already used by another app. The previous shortcut is unchanged."
        _ = register(previous)
        return false
    }

    /// Drop the Carbon registration while Settings is listening for a new shortcut.
    func pause() {
        paused = true
        unregister()
    }

    func resume() {
        guard paused else { return }
        paused = false
        applyFromDefaults()
    }

    /// Self-test: hold a shortcut so a later apply of the same keys fails as "already used".
    func occupyForTest(_ hotkey: RecordHotKey) -> EventHotKeyRef? {
        installHandler()
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: signature, id: 99)
        let status = RegisterEventHotKey(UInt32(hotkey.keyCode), HotkeyPref.carbonModifiers(hotkey.cocoaModifiers),
                                         id, GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref)
        return status == noErr ? ref : nil
    }

    func releaseForTest(_ ref: EventHotKeyRef?) {
        if let ref { UnregisterEventHotKey(ref) }
    }

    fileprivate func fire() {
        onPress()
    }

    @discardableResult
    private func register(_ hotkey: RecordHotKey?) -> Bool {
        guard let hotkey else { registered = nil; return true }
        installHandler()
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: signature, id: hotKeyID)
        let status = RegisterEventHotKey(UInt32(hotkey.keyCode), HotkeyPref.carbonModifiers(hotkey.cocoaModifiers),
                                         id, GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref)
        guard status == noErr, let ref else {
            registered = nil
            hotKeyRef = nil
            return false
        }
        hotKeyRef = ref
        registered = hotkey
        return true
    }

    private func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
        registered = nil
    }

    private func installHandler() {
        guard handlerRef == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), recordHotKeyEventHandler, 1, &spec, nil, &handlerRef)
    }
}

private let recordHotKeyEventHandler: EventHandlerUPP = { _, event, _ in
    var id = EventHotKeyID()
    let err = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
    guard err == noErr, id.signature == 0x4C54484B, id.id == 1 else { return OSStatus(eventNotHandledErr) }
    DispatchQueue.main.async { RecordHotKeyCenter.shared.fire() }
    return noErr
}

/// Settings control: click, then press the shortcut. Escape cancels. Delete clears.
final class HotkeyRecorderButton: NSButton {
    var onCapture: (RecordHotKey) -> Void = { _ in }
    var onClear: () -> Void = {}
    var onBegin: () -> Void = {}
    var onEnd: () -> Void = {}
    private(set) var recording = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setButtonType(.momentaryPushIn)
        title = HotkeyPref.display(HotkeyPref.stored)
        if #available(macOS 26, *) {
            bezelStyle = .glass
            borderShape = .capsule
        } else {
            bezelStyle = .rounded
        }
        setContentHuggingPriority(.required, for: .horizontal)
        widthAnchor.constraint(greaterThanOrEqualToConstant: 108).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }

    func show(_ hotkey: RecordHotKey?) {
        guard !recording else { return }
        title = HotkeyPref.display(hotkey)
    }

    override func mouseDown(with event: NSEvent) {
        if recording { cancelRecording(); return }
        beginRecording()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording else { return super.performKeyEquivalent(with: event) }
        handle(event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard recording else { super.keyDown(with: event); return }
        handle(event)
    }

    override func flagsChanged(with event: NSEvent) {
        guard recording else { super.flagsChanged(with: event); return }
    }

    override func resignFirstResponder() -> Bool {
        if recording { cancelRecording() }
        return super.resignFirstResponder()
    }

    /// A view taken out of its window is not asked to resign, and would keep the global shortcut off.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        cancelRecording()
        super.viewWillMove(toWindow: newWindow)
    }

    private func beginRecording() {
        recording = true
        title = "Type shortcut"
        onBegin()
        window?.makeFirstResponder(self)
    }

    private func cancelRecording() {
        guard recording else { return }
        recording = false
        onEnd()
        show(HotkeyPref.stored)
    }

    private func handle(_ event: NSEvent) {
        if event.keyCode == 53 { cancelRecording(); return } // Escape
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.keyCode == 51, flags.isEmpty { // Delete, no modifiers
            recording = false
            onClear()
            onEnd()
            show(HotkeyPref.stored)
            return
        }
        switch HotkeyPref.parse(event) {
        case .success(let hotkey):
            recording = false
            onCapture(hotkey)
            onEnd()
            show(HotkeyPref.stored)
        case .failure:
            NSSound.beep()
        }
    }
}

/// `--selftest-hotkey <folder>`: store and read a shortcut, reject bad ones, dump Settings, try Carbon registration.
func selftestHotKey(_ folder: URL) {
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var problems: [String] = []
    func check(_ ok: Bool, _ message: String) { if !ok { problems.append(message) } }

    let defaults = UserDefaults.standard
    let domain = Bundle.main.bundleIdentifier ?? ""
    let persistent = defaults.persistentDomain(forName: domain) ?? [:]
    let savedCode = persistent[HotkeyPref.codeKey]
    let savedMods = persistent[HotkeyPref.modifiersKey]
    defer {
        var kept = defaults.persistentDomain(forName: domain) ?? [:]
        if let savedCode { kept[HotkeyPref.codeKey] = savedCode } else { kept.removeValue(forKey: HotkeyPref.codeKey) }
        if let savedMods { kept[HotkeyPref.modifiersKey] = savedMods } else { kept.removeValue(forKey: HotkeyPref.modifiersKey) }
        defaults.setPersistentDomain(kept, forName: domain)
        RecordHotKeyCenter.shared.apply(nil)
    }

    check(HotkeyPref.display(nil) == "None", "empty display is not None")
    let sample = RecordHotKey(keyCode: 15, modifiers: [.control, .option, .command])
    check(HotkeyPref.display(sample) == "⌃⌥⌘R", "macOS display of Control-Option-Command-R is \(HotkeyPref.display(sample))")
    if case .failure(.noModifier) = HotkeyPref.parse(keyCode: 15, modifiers: []) {} else { problems.append("a bare R was accepted") }
    if case .failure(.modifierOnly) = HotkeyPref.parse(keyCode: 55, modifiers: [.command]) {} else { problems.append("Command alone was accepted") }
    if case .failure(.noModifier) = HotkeyPref.parse(keyCode: 15, modifiers: [.shift]) {} else { problems.append("Shift-R was accepted") }
    if case .success(let parsed) = HotkeyPref.parse(keyCode: 15, modifiers: [.control, .option, .command]) {
        check(parsed == sample, "Control-Option-Command-R did not parse")
    } else {
        problems.append("Control-Option-Command-R was rejected")
    }

    HotkeyPref.save(nil)
    check(HotkeyPref.stored == nil, "cleared shortcut still reads as set")
    HotkeyPref.save(sample)
    check(HotkeyPref.stored == sample, "saved shortcut did not read back")
    check(defaults.integer(forKey: HotkeyPref.codeKey) == 15, "key code was not stored")

    let registered = RecordHotKeyCenter.shared.apply(sample)
    check(registered, "Carbon could not register Control-Option-Command-R: \(RecordHotKeyCenter.shared.lastError ?? "unknown")")
    check(RecordHotKeyCenter.shared.registered == sample, "registered shortcut is not the one that was saved")

    let pane = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
    let box = HotkeyRecorderButton()
    var listening = false
    box.onBegin = { listening = true }
    box.onEnd = { listening = false }
    pane.contentView?.addSubview(box)
    if let click = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                      context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { box.mouseDown(with: click) }
    check(listening, "a click on the shortcut box did not start listening")
    box.removeFromSuperview()
    check(!listening, "the shortcut box still listens after its pane was replaced")

    let window = StatusWindow()
    window.fill(PipelineStatus(health: ["Checking…"]))
    window.dump(toText: folder.appendingPathComponent("settings.txt"),
                image: folder.appendingPathComponent("settings.png"))

    let taken = RecordHotKey(keyCode: 15, modifiers: [.control, .option, .shift, .command])
    let occupant = RecordHotKeyCenter.shared.occupyForTest(taken)
    check(occupant != nil, "could not occupy a shortcut to test a failed registration")
    let failed = RecordHotKeyCenter.shared.apply(taken)
    if failed { HotkeyPref.save(taken) }
    check(!failed, "a taken shortcut was accepted")
    check(HotkeyPref.stored == sample, "a failed registration changed the stored shortcut")
    check(RecordHotKeyCenter.shared.registered == sample, "a failed registration dropped the previous shortcut")
    check((RecordHotKeyCenter.shared.lastError ?? "").contains("already used"), "failed registration did not say the shortcut was taken")
    RecordHotKeyCenter.shared.releaseForTest(occupant)

    HotkeyPref.save(nil)
    RecordHotKeyCenter.shared.apply(nil)
    window.fill(PipelineStatus(health: ["Checking…"]))
    window.dump(toText: folder.appendingPathComponent("settings-cleared.txt"),
                image: folder.appendingPathComponent("settings-cleared.png"))

    var lines = [
        "stored \(HotkeyPref.display(sample))",
        "cleared \(HotkeyPref.display(HotkeyPref.stored))",
        "registered \(registered ? "yes" : "no")",
        "conflict \(failed ? "accepted" : "kept previous")",
    ]
    if !problems.isEmpty { lines.append("FAILED: " + problems.joined(separator: "; ")) }
    else { lines.append("OK") }
    try? lines.joined(separator: "\n").write(to: folder.appendingPathComponent("hotkey-status.txt"),
                                             atomically: true, encoding: .utf8)
}

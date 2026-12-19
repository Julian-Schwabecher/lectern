// Menu bar preferences: whether Lectern is in the menu bar, the idle icon, the recording
// display, and which commands the status menu offers, in which order. Settings writes these;
// the status item reads them. Older installs keep the per-command switches; the editor also
// writes menuBarItemOrder.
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
    static let markFollowKey = "menuBarItemMarkFollow"
    static let markMattersKey = "menuBarItemMarkMatters"
    static let markDeadlineKey = "menuBarItemMarkDeadline"
    static let orderKey = "menuBarItemOrder"

    static let stopID = "stop"
    static let recordID = "record"
    static let systemAudioID = "systemAudio"
    static let classID = "class"
    static let oneOffID = "oneOff"
    static let markFollowID = "markFollow"
    static let markMattersID = "markMatters"
    static let markDeadlineID = "markDeadline"
    static let problemID = "problem"
    static let openID = "open"
    static let quitID = "quit"

    /// Today's menu, idle and recording together. Stop sits first so a recording still starts with Stop & save.
    static let defaultOrder = [
        stopID, recordID, systemAudioID, classID, oneOffID,
        markFollowID, markMattersID, markDeadlineID, problemID, openID, quitID,
    ]

    static let defaults: [String: Any] = [
        showKey: true, iconKey: "mic", dotKey: true, timeKey: true,
        recordKey: true, systemAudioKey: true, classKey: true, oneOffKey: true,
        marksKey: true, problemKey: true, openKey: true, quitKey: true,
        markFollowKey: true, markMattersKey: true, markDeadlineKey: true,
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

    enum When { case idle, recording, both }
    enum Group { case commands, rest, quit }

    struct Command {
        let id: String
        let title: String
        let subtitle: String
        let symbol: String
        let when: When
        let group: Group
        let locked: Bool
    }

    static let commands: [Command] = [
        Command(id: stopID, title: "Stop & save", subtitle: "Always on the menu while recording.",
                symbol: "stop.fill", when: .recording, group: .commands, locked: true),
        Command(id: recordID, title: "Record", subtitle: "Start the microphone. The name comes from the class on now, or from what was said.",
                symbol: "record.circle", when: .idle, group: .commands, locked: false),
        Command(id: systemAudioID, title: "Record system audio", subtitle: "Record one app, such as a browser or a call.",
                symbol: "speaker.wave.2.fill", when: .idle, group: .commands, locked: false),
        Command(id: classID, title: "Record for class", subtitle: "One click, named after a class on the schedule.",
                symbol: "graduationcap", when: .idle, group: .commands, locked: false),
        Command(id: oneOffID, title: "One-off recording", subtitle: "Start at once. Kept out of the course folders, and named from what was said.",
                symbol: "ellipsis.circle", when: .idle, group: .commands, locked: false),
        Command(id: markFollowID, title: "Didn't follow", subtitle: "A mark while recording.",
                symbol: "questionmark.circle", when: .recording, group: .commands, locked: false),
        Command(id: markMattersID, title: "This matters", subtitle: "A mark while recording.",
                symbol: "star", when: .recording, group: .commands, locked: false),
        Command(id: markDeadlineID, title: "Deadline", subtitle: "A mark while recording.",
                symbol: "calendar.badge.clock", when: .recording, group: .commands, locked: false),
        Command(id: problemID, title: "Problem warning", subtitle: "A ⚠ item when something needs seeing.",
                symbol: "exclamationmark.triangle", when: .both, group: .rest, locked: false),
        Command(id: openID, title: "Open Lectern", subtitle: "Opens the app window.",
                symbol: "macwindow", when: .both, group: .rest, locked: false),
        Command(id: quitID, title: "Quit", subtitle: "Quits Lectern from the menu bar.",
                symbol: "power", when: .both, group: .quit, locked: false),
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

    static func command(_ id: String) -> Command? { commands.first { $0.id == id } }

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

    /// Saved order, or nil when this install has never used the editor.
    static func savedOrder() -> [String]? {
        let d = UserDefaults.standard
        if let list = d.array(forKey: orderKey) as? [String] {
            return sanitize(list)
        }
        guard let raw = d.string(forKey: orderKey) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        let clean = sanitize(trimmed.split(separator: ",").map { String($0) })
        return clean.isEmpty ? nil : clean
    }

    static func sanitize(_ ids: [String]) -> [String] {
        var out: [String] = []
        for id in ids {
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            if command(trimmed) != nil, !out.contains(trimmed) { out.append(trimmed) }
        }
        return out
    }

    /// Whether the older per-command switch (or a mark switch) still wants this item.
    static func boolMember(_ id: String) -> Bool {
        switch id {
        case stopID: return true
        case recordID: return on(recordKey)
        case systemAudioID: return on(systemAudioKey)
        case classID: return on(classKey)
        case oneOffID: return on(oneOffKey)
        case markFollowID: return on(marksKey) && on(markFollowKey)
        case markMattersID: return on(marksKey) && on(markMattersKey)
        case markDeadlineID: return on(marksKey) && on(markDeadlineKey)
        case problemID: return on(problemKey)
        case openID: return on(openKey)
        case quitID: return on(quitKey)
        default: return false
        }
    }

    /// Items on the menu, in order. Stop is always kept so a recording can be saved.
    static func orderedMembers() -> [String] {
        let base = savedOrder() ?? defaultOrder
        var out: [String] = []
        for id in base where (id == stopID || boolMember(id)) && !out.contains(id) {
            out.append(id)
        }
        if savedOrder() == nil {
            for id in defaultOrder where (id == stopID || boolMember(id)) && !out.contains(id) {
                out.append(id)
            }
        }
        if !out.contains(stopID) { out.insert(stopID, at: 0) }
        return out
    }

    static func shownIDs(recording: Bool) -> [String] {
        orderedMembers().filter { id in
            guard let cmd = command(id) else { return false }
            switch cmd.when {
            case .both: return true
            case .idle: return !recording
            case .recording: return recording
            }
        }
    }

    static func paletteIDs() -> [String] {
        let onMenu = Set(orderedMembers())
        return commands.map(\.id).filter { $0 != stopID && !onMenu.contains($0) }
    }

    static func previewTitle(_ id: String) -> String {
        return command(id)?.title ?? id
    }

    static func previewSubtitle(_ id: String) -> String? {
        nil
    }

    /// Writes membership and order together, so the status menu and the older switches stay in step.
    static func saveMenu(_ ids: [String]) {
        var clean = sanitize(ids)
        if !clean.contains(stopID) { clean.insert(stopID, at: 0) }
        UserDefaults.standard.set(clean.joined(separator: ","), forKey: orderKey)
        let set = Set(clean)
        UserDefaults.standard.set(set.contains(recordID), forKey: recordKey)
        UserDefaults.standard.set(set.contains(systemAudioID), forKey: systemAudioKey)
        UserDefaults.standard.set(set.contains(classID), forKey: classKey)
        UserDefaults.standard.set(set.contains(oneOffID), forKey: oneOffKey)
        UserDefaults.standard.set(set.contains(problemID), forKey: problemKey)
        UserDefaults.standard.set(set.contains(openID), forKey: openKey)
        UserDefaults.standard.set(set.contains(quitID), forKey: quitKey)
        let follow = set.contains(markFollowID)
        let matters = set.contains(markMattersID)
        let deadline = set.contains(markDeadlineID)
        UserDefaults.standard.set(follow, forKey: markFollowKey)
        UserDefaults.standard.set(matters, forKey: markMattersKey)
        UserDefaults.standard.set(deadline, forKey: markDeadlineKey)
        UserDefaults.standard.set(follow || matters || deadline, forKey: marksKey)
    }

    static func add(_ id: String, before: String?) {
        guard command(id) != nil, id != stopID else { return }
        var ids = orderedMembers().filter { $0 != id }
        if let before, let i = ids.firstIndex(of: before) { ids.insert(id, at: i) }
        else { ids.append(id) }
        saveMenu(ids)
    }

    static func remove(_ id: String) {
        guard command(id)?.locked != true else { return }
        saveMenu(orderedMembers().filter { $0 != id })
    }

    /// Reorders using the items visible in one preview, leaving the other state's items in place.
    static func reorder(visible: [String], recording: Bool) {
        let current = orderedMembers()
        let moving = Set(shownIDs(recording: recording))
        var nextVisible = visible.filter { moving.contains($0) }
        for id in shownIDs(recording: recording) where !nextVisible.contains(id) { nextVisible.append(id) }
        var i = 0
        var out: [String] = []
        for id in current {
            if moving.contains(id) {
                if i < nextVisible.count { out.append(nextVisible[i]); i += 1 }
            } else {
                out.append(id)
            }
        }
        while i < nextVisible.count { out.append(nextVisible[i]); i += 1 }
        saveMenu(out)
    }

    static func insert(_ id: String, atVisible index: Int, recording: Bool) {
        guard command(id) != nil else { return }
        if id == stopID { return }
        var members = orderedMembers().filter { $0 != id }
        let visible = members.filter { shown in
            guard let cmd = command(shown) else { return false }
            switch cmd.when {
            case .both: return true
            case .idle: return !recording
            case .recording: return recording
            }
        }
        let clamped = max(0, min(index, visible.count))
        if clamped < visible.count, let at = members.firstIndex(of: visible[clamped]) {
            members.insert(id, at: at)
        } else if let last = visible.last, let at = members.firstIndex(of: last) {
            members.insert(id, at: at + 1)
        } else {
            members.append(id)
        }
        saveMenu(members)
    }

    static var openReachableNote: String? {
        guard on(showKey), !orderedMembers().contains(openID) else { return nil }
        return "Open Lectern is off the menu. The Dock icon and this window still open the app. Settings stays under Lectern → Settings… while the window is open."
    }
}

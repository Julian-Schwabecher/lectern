// Settings → General: Transcription, Claude and Classes. What Set up… doesn't ask: when the draft is written, which machine
// makes the accurate version, what happens while this Mac is asleep, the two steps that can ask Claude, where class times
// come from, and word lists from course files. A change counts at once and lands in setup.json and the background jobs.
import Cocoa

final class MoreSettings: NSObject, NSTextFieldDelegate {
    // What the app does with a change, and where it looks. A self-test puts its own here.
    var load: () -> Setup? = loadSetup
    /// Save one change. `wakes`: what this Mac does at 1:30 from now on, when that changed with it.
    var apply: (_ change: (inout Setup) -> Void, _ wakes: Bool?) -> Void = { _, _ in }
    /// Save where class times come from, and what that means for the reminder.
    var applyTimes: (String) -> Void = { _ in }
    /// Set or remove the 1:30 wake. Answers with what went wrong, or "".
    var onWake: (Bool, @escaping (String) -> Void) -> Void = { _, done in done("") }
    /// Whether macOS wakes this Mac at 1:30. That asks a tool, so it happens off the main thread.
    var readWake: (@escaping (Bool?) -> Void) -> Void = { done in
        DispatchQueue.global(qos: .userInitiated).async {
            let wakes = wakeIsSet()
            DispatchQueue.main.async { done(wakes) }
        }
    }
    var cloudClients: () -> CloudStore = loadCloudStore
    /// The pair in use. Settings → Models can have changed it since setup.json was written.
    var accurateModel: (Setup) -> String = { savedModelChoice()?.accurate ?? $0.accurateModel }
    var claudeState: () -> (sort: Bool, notes: Bool) = agentClaudeState
    var claudeCLI: () -> String? = claudeCLIPath
    var scheduleCleared: () -> Bool = { false }
    var pickFolder: () -> URL? = { chooseFolder("The folder with the syllabus, slides, or notes for this class") }
    /// Reads the course files and writes the lists. Answers with a line for each class.
    var makeLists: (Setup, @escaping ([String]) -> Void) -> Void = { s, done in
        let root = meetingsDir
        DispatchQueue.global(qos: .userInitiated).async {
            let notes = writeWordLists(s, root: root)
            DispatchQueue.main.async { done(notes) }
        }
    }

    private enum When { static let ids = ["soon", "plugged", "overnight"], titles = ["Soon after a recording", "Only when plugged in", "Overnight"] }
    private enum Times { static let ids = ["calendar", "later", "none"], titles = ["Calendar or timetable", "Not yet", "No classes"] }
    private static let atNight = "Transcripts"      // the row an Intel Mac has where others choose when the draft is written
    private static let here = intelMac ? "None" : "This Mac", elsewhere = "Another machine"
    private static let sleeps = "Don't wake it", wakes = "Wake it at 1:30", drafts = "Fast drafts only"
    private static let most = 8     // classes at a time

    private let transcription = CardView(), claude = CardView(), classes = CardView()
    private let transcriptionNote = wrappingLabel(" ", size: 11, color: .secondaryLabelColor)
    private let claudeNote = wrappingLabel(" ", size: 11, color: .secondaryLabelColor)
    private let whenPopup = NSPopUpButton(), hostPopup = NSPopUpButton(), sleepPopup = NSPopUpButton(), timesPopup = NSPopUpButton()
    private let hostField = NSTextField()
    private let sortSwitch = NSSwitch(), notesSwitch = NSSwitch()
    private var about: [String: NSTextField] = [:]   // the grey line of each row, by its title
    private let addButton = glassButton("Add a class", target: nil, action: nil)
    private let makeButton = glassButton("Make word lists", role: .primary, target: nil, action: nil)

    private var wakeRead: Bool?         // what macOS said last. nil in a test copy, and until it has answered
    private var wakeAsks = 0            // an answer from before a change is an old one
    private var wakeBusy = false        // macOS is asking for the password
    private var wakeProblem = ""
    private var hostOpen = false        // Another machine is picked, and it has no login yet
    private var hostTyped: String?      // what is in the field and was not saved
    private var drafted: [ClassDraft] = []
    private var listsBusy = false
    private var listNotes: [String] = []

    /// A class whose word list is being started. It is gone once the list is made.
    private final class ClassDraft {
        let name = NSTextField(), match = NSTextField()
        let place = label("No course files yet", size: 11, color: .secondaryLabelColor)
        let pick = glassButton("Course files…", target: nil, action: nil)
        let remove = glassButton("Remove", role: .remove, target: nil, action: nil)
        var folder = "" {
            didSet { place.stringValue = shortHomePath(expandPath(folder)); place.toolTip = place.stringValue }
        }
        var setupClass: SetupClass { SetupClass(name: name.stringValue, match: match.stringValue, folder: folder) }
    }

    // MARK: the cards

    func build(in page: PageView) {
        for (popup, title, action) in [(whenPopup, "Draft", #selector(pickWhen)), (hostPopup, "Accurate pass", #selector(pickHost)),
                                       (sleepPopup, "When this Mac is asleep", #selector(pickSleep)), (timesPopup, "Class times", #selector(pickTimes))] {
            popup.target = self
            popup.action = action
            popup.setAccessibilityLabel(title)
            glassify(popup)
        }
        whenPopup.addItems(withTitles: When.titles)
        hostPopup.addItems(withTitles: [Self.here, Self.elsewhere])
        timesPopup.addItems(withTitles: Times.titles)
        hostField.placeholderString = "name@host"
        hostField.setAccessibilityLabel("SSH login of the other machine")
        hostField.target = self
        hostField.action = #selector(saveHost)
        hostField.delegate = self
        hostField.widthAnchor.constraint(equalToConstant: 190).isActive = true
        for (toggle, title) in [(sortSwitch, "Sort recordings with Claude Haiku"), (notesSwitch, "Write study notes")] {
            toggle.target = self
            toggle.action = #selector(flipClaude(_:))
            toggle.setAccessibilityLabel(title)
        }
        addButton.target = self
        addButton.action = #selector(addClass)
        makeButton.target = self
        makeButton.action = #selector(make)

        let place = vstack([hostPopup, hostField], spacing: 6, align: .trailing)
        place.detachesHiddenViews = true
        let night = hstack([sleepPopup])
        night.detachesHiddenViews = true
        if intelMac { add(Self.atNight, to: transcription, IconTile("moon.fill", color: .systemTeal), valueLabel("At night")) }
        else { add("Draft", to: transcription, IconTile("hare.fill", color: .systemTeal), whenPopup) }
        add("Accurate pass", to: transcription, IconTile("sparkles", color: .systemPurple), place)
        add("When this Mac is asleep", to: transcription, IconTile("alarm.fill", color: .systemIndigo), night)
        add("Sort recordings with Claude Haiku", to: claude, IconTile("tray.2.fill", color: .systemOrange), sortSwitch)
        add("Write study notes", to: claude, IconTile("note.text", color: .systemYellow), notesSwitch)
        about["Sort recordings with Claude Haiku"]?.stringValue = "When a recording's name and folder don't say its class, about 1,000 words of its transcript go to Claude to pick one. Without it, the timetable and the word lists sort on their own."
        about["Write study notes"]?.stringValue = (intelMac ? "The night's transcript goes" : "After the accurate pass, the transcript goes") + " to Claude Sonnet, which writes notes next to it."
        fillClasses()
        page.section("Transcription", transcription, footnote: transcriptionNote)
        page.section("Claude", claude, footnote: claudeNote)
        page.section("Classes", classes)
    }

    /// The line under the title is kept, because it follows the choice beside it.
    private func add(_ title: String, to card: CardView, _ icon: IconTile, _ control: NSView) {
        let row = formRow(title, subtitle: " ", icon: icon, accessory: control)
        func line(_ v: NSView) -> WrapLabel? { v as? WrapLabel ?? v.subviews.lazy.compactMap { line($0) }.first }
        about[title] = line(row)
        card.add(row, separatorInset: 48)
    }

    /// Drawn again only when a class is added or removed, or the lists are made: its fields keep what is typed.
    private func fillClasses() {
        classes.removeAllRows()
        add("Class times", to: classes, IconTile("calendar", color: .systemRed), timesPopup)
        add("Word lists from course files", to: classes, IconTile("character.book.closed.fill", color: .systemBlue), addButton)
        about["Word lists from course files"]?.stringValue = listNotes.isEmpty
            ? "Names the models don't know, such as Toulmin, get misheard. Lectern can start a class's word list from a syllabus, slides or notes. Delete ordinary words from it afterwards, in Dictionary."
            : listNotes.joined(separator: "\n")
        for (i, draft) in drafted.enumerated() {
            for (field, hint, width) in [(draft.name, "Class name", 150), (draft.match, "Nicknames, e.g. PHYS110", 190)] as [(NSTextField, String, CGFloat)] where field.delegate == nil {
                field.placeholderString = hint
                field.setAccessibilityLabel(hint)
                field.delegate = self
                field.widthAnchor.constraint(equalToConstant: width).isActive = true
            }
            draft.place.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            draft.place.lineBreakMode = .byTruncatingMiddle
            for (button, action) in [(draft.pick, #selector(pickFiles(_:))), (draft.remove, #selector(removeClass(_:)))] {
                button.target = self
                button.action = action
                button.tag = i
            }
            let lines = [hstack([draft.name, draft.match, spacer(), draft.remove]), hstack([draft.pick, draft.place, spacer()])]
            let row = vstack(lines, spacing: 6)
            for line in lines { line.widthAnchor.constraint(equalTo: row.widthAnchor).isActive = true }   // so Remove ends where the controls above it do
            classes.add(row, separatorInset: 48)
        }
        if !drafted.isEmpty { classes.add(hstack([spacer(), makeButton]), separatorInset: 48) }
        sync()
    }

    // MARK: what they show

    /// Every 15 seconds while General is up, and after each change. It draws nothing anew and leaves a field that someone types in alone.
    func sync() {
        show()
        guard !wakeBusy else { return }
        wakeAsks += 1
        let ask = wakeAsks
        readWake { [weak self] wakes in
            guard let self, ask == self.wakeAsks, !self.wakeBusy, wakes != self.wakeRead else { return }
            self.wakeRead = wakes
            self.show()
        }
    }

    /// This Mac wakes at 1:30. A password can have been refused, or an older Lectern left the wake on, so macOS knows better than setup.json.
    private func wakesNow(_ s: Setup) -> Bool { wakeRead ?? (s.overnight == "wake") }

    private func show() {
        let saved = load(), ready = saved?.completed == true, s = saved ?? Setup()
        for control in [whenPopup, hostPopup, timesPopup, hostField, sortSwitch, notesSwitch] as [NSControl] { control.isEnabled = ready }
        sleepPopup.isEnabled = ready && !wakeBusy
        whenPopup.selectItem(at: When.ids.firstIndex(of: s.when) ?? 0)
        put(about["Draft"], ["Within a few minutes of a recording landing, whenever this Mac is awake.",
                                       "The draft waits until this Mac is on power.",
                                       "Between 1:00 and 7:00, and only on power."][whenPopup.indexOfSelectedItem])
        if intelMac { put(about[Self.atNight], "An Intel Mac records by day and transcribes at night, \(Night.saved().hours), while it is awake and plugged in. A lecture's transcript is there the next morning.") }
        // On an Intel Mac it is off because no other machine does it, and this is where one is named.
        let store = cloudClients(), client = store.name(store.accurate), off = accurateModel(s) == "off" && !(intelMac && s.host.isEmpty)
        let host = off ? "" : s.host
        showHost(host, off: off, client: client)
        showSleep(s, host: host, off: off, client: client)

        let state = claudeState()
        sortSwitch.state = s.claudeSort ?? state.sort ? .on : .off
        notesSwitch.state = s.claudeNotes ?? state.notes ? .on : .off
        let cli = claudeCLI() == nil
            ? "The Claude Code CLI isn't on this Mac yet (claude.com/claude-code). Until it is, sorting uses the timetable and word lists, and no notes are written."
            : "Both use the Claude Code CLI on this Mac and your own Claude account."
        put(claudeNote, "\(cli) With both off, nothing leaves this Mac for Claude.")
        put(transcriptionNote, ready ? "A change here or under Claude counts at once. A pass that is running can start over because of it."
            : "Finish Set up… below first. These choices, Claude and Classes can be changed after that.")

        // Clear schedule leaves none, whatever was chosen before it.
        let times = s.schedule == "calendar" && scheduleCleared() ? "later" : s.schedule
        timesPopup.selectItem(at: Times.ids.firstIndex(of: times) ?? 0)
        put(about["Class times"], ["Lectern asks to record a few minutes after a class starts. Settings → Recording sets how long after. A timetable can be added on Schedule.",
                                   "Add classes on Schedule when you have them. There are no reminders until then.",
                                   "Meetings only. No reminder before a class."][timesPopup.indexOfSelectedItem])
        addButton.isEnabled = ready && !listsBusy && drafted.count < Self.most
        for draft in drafted {
            for control in [draft.name, draft.match, draft.pick, draft.remove] as [NSControl] { control.isEnabled = ready && !listsBusy }
        }
        makeButton.title = listsBusy ? "Reading…" : "Make word lists"
        makeButton.isEnabled = ready && !listsBusy && drafted.allSatisfy { sanitizedClassName($0.name.stringValue) != nil }
    }

    /// Setting the same words again would make the row measure itself again.
    private func put(_ line: NSTextField?, _ text: String) {
        if let line, line.stringValue != text { line.stringValue = text }
    }

    private func showHost(_ host: String, off: Bool, client: String?) {
        if off { hostOpen = false; hostTyped = nil }
        let away = hostOpen || !host.isEmpty
        hostPopup.isHidden = off
        hostField.isHidden = off || !away
        hostPopup.selectItem(withTitle: away ? Self.elsewhere : Self.here)
        if hostTyped == nil, hostField.currentEditor() == nil, hostField.stringValue != host { hostField.stringValue = host }
        let place = !host.isEmpty ? "on \(host)" : intelMac ? "off" : "on this Mac"
        let text: String
        if off {
            text = "\(client.map { "\($0) makes the accurate version" } ?? "The accurate pass is off"), so there is nothing to send to another machine."
        } else if let typed = hostTyped, !typed.isEmpty, !validHost(typed) {
            text = "That is no SSH login yet. One looks like me@192.168.1.20 or me@gpu. Until then the accurate pass stays \(place)."
        } else if let typed = hostTyped, !typed.isEmpty {
            text = "Press Return to use \(typed.trimmingCharacters(in: .whitespacesAndNewlines))."
        } else if away, host.isEmpty || hostTyped != nil {
            text = "Type its SSH login, such as me@192.168.1.20 or me@gpu, and press Return. Until then the accurate pass stays \(place)."
        } else if let client {
            text = away ? "\(client) makes the accurate version, so nothing is sent to \(host)." : "\(client) makes the accurate version, without another machine."
        } else if away {
            text = "The recording is copied to \(host) over SSH, and this Mac can sleep once it has been sent. The account, the key and the model on that machine are a one-time setup."
        } else if intelMac {
            text = "The transcript made at night is the only one. Another computer that you leave on can make a more accurate version, if it has an NVIDIA GPU."
        } else {
            text = "It runs on this Mac. Another computer that you leave on can do it instead, if it has an NVIDIA GPU."
        }
        put(about["Accurate pass"], text)
    }

    private func showSleep(_ s: Setup, host: String, off: Bool, client: String?) {
        let wakes = wakesNow(s), overnight = s.when == "overnight", plugged = s.when == "plugged" ? " and plugged in" : ""
        let local = client == nil && host.isEmpty && !off && !intelMac   // the accurate version is made on this Mac, at night
        let password = " Waking it replaces any other scheduled wake, and macOS asks for your password."
        let kept = "Lectern keeps this Mac awake until the work is done, if it is plugged in. Leave the lid open to be sure."
        let titles = [Self.sleeps, Self.wakes] + (local ? [Self.drafts] : [])
        if sleepPopup.itemTitles != titles {
            sleepPopup.removeAllItems()
            sleepPopup.addItems(withTitles: titles)
        }
        sleepPopup.isHidden = !local && !overnight && !wakes
        if wakeBusy { return }      // the choice stands until macOS has its answer
        let skips = local && s.overnight == "skip"
        sleepPopup.selectItem(withTitle: skips ? Self.drafts : wakes ? Self.wakes : Self.sleeps)
        var text: String
        if intelMac {
            text = wakes ? "This Mac wakes every night at 1:30 to transcribe. \(kept)"
                : "A Mac that is asleep makes no transcripts. Leave it awake and plugged in at night, or let it wake at 1:30." + password
        } else if !local && !overnight {
            if let client {
                text = "\(client) makes the accurate version as soon as a draft is ready, by day too. The draft runs while this Mac is awake\(plugged). Nothing has to run overnight."
            } else if off {
                text = "There is no accurate pass, and the draft runs while this Mac is awake\(plugged). Nothing has to run overnight."
            } else {
                text = "\(host) runs the accurate pass whenever a draft is ready. This Mac can sleep once the recording has been sent. The draft still needs this Mac awake\(plugged)."
            }
            if wakes { text += " This Mac still wakes at 1:30, and macOS asks for your password to stop that." }
        } else if skips {
            text = "No second pass on this Mac." + (overnight ? " The draft waits for a night this Mac is left awake and plugged in." : "")
            if wakes { text += " This Mac still wakes at 1:30. Choose \(Self.drafts) again to stop that; macOS asks for your password." }
        } else if wakes {
            text = "This Mac wakes every night. \(kept)"
        } else if local {
            text = "The accurate pass runs between 1:00 and 7:00, while this Mac is awake and plugged in. A sleeping Mac can miss it, and one night awake clears a backlog." + password
        } else {
            text = "The draft waits for 1:00–7:00, and runs on a night this Mac is left awake and plugged in." + password
        }
        put(about["When this Mac is asleep"], wakeProblem.isEmpty ? text : "\(wakeProblem) \(text)")
    }

    // MARK: changes

    private func save(wakes: Bool? = nil, _ change: (inout Setup) -> Void) {
        apply(change, wakes)
        sync()
    }

    @objc private func pickWhen() {
        let when = When.ids[whenPopup.indexOfSelectedItem]
        wakeProblem = ""
        save { $0.when = when }
    }

    @objc private func pickHost() {
        if hostPopup.titleOfSelectedItem == Self.elsewhere {
            guard load()?.host.isEmpty != false else { return }
            hostOpen = true
            sync()
            hostField.window?.makeFirstResponder(hostField)
            return
        }
        hostOpen = false
        hostTyped = nil
        hostField.abortEditing()
        hostField.stringValue = ""
        wakeProblem = ""
        if load()?.host.isEmpty == false { save { $0.host = "" } } else { sync() }
    }

    /// Return, or the field is left. What is no login stays in the field, and nothing is changed.
    @objc private func saveHost() {
        guard let typed = hostTyped else { return }
        let host = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if validHost(host) {
            hostTyped = nil
            hostOpen = false
            hostField.stringValue = host
            wakeProblem = ""
            if host != load()?.host {
                save {
                    $0.host = host
                    // The pass was off for want of a machine, so it gets that machine's model.
                    if intelMac, $0.accurateModel == "off" { $0.accurateModel = loadModelCatalog().map { recommendedPair($0, host: host).accurate } ?? "cohere2" }
                }
                return
            }
        }
        sync()
    }

    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSTextField === hostField { hostTyped = hostField.stringValue }
        show()
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        if notification.object as? NSTextField === hostField { saveHost() }
    }

    /// The password is only for a wake that changes. Fast drafts only counts without it too.
    @objc private func pickSleep() {
        guard let s = load(), !wakeBusy else { return }
        let picked = sleepPopup.titleOfSelectedItem, wake = picked == Self.wakes
        // With two choices, Fast drafts only from before stays what it is without a wake.
        let answer = wake ? "wake" : picked == Self.drafts || (sleepPopup.numberOfItems == 2 && s.overnight == "skip") ? "skip" : "leave"
        wakeProblem = ""
        guard wake != wakesNow(s) else {
            if answer != s.overnight { save { $0.overnight = answer } } else { sync() }
            return
        }
        if answer == "skip", s.overnight != "skip" { apply({ $0.overnight = "skip" }, nil) }
        wakeBusy = true
        show()
        onWake(wake) { [weak self] wrong in
            guard let self else { return }
            self.wakeBusy = false
            if wrong.isEmpty {
                if self.wakeRead != nil { self.wakeRead = wake }
                self.save(wakes: wake) { $0.overnight = answer }
                return
            }
            let why = wrong == "cancelled" ? ", because macOS did not get your password." : ": \(wrong)."
            self.wakeProblem = wake ? "The wake was not set\(why)" : "The wake was not removed\(why)"
            self.sync()
        }
    }

    @objc private func flipClaude(_ sender: NSSwitch) {
        let on = sender.state == .on
        if sender === sortSwitch { save { $0.claudeSort = on } } else { save { $0.claudeNotes = on } }
    }

    @objc private func pickTimes() {
        applyTimes(Times.ids[timesPopup.indexOfSelectedItem])
        sync()
    }

    // MARK: word lists

    @objc private func addClass() {
        guard drafted.count < Self.most else { return }
        drafted.append(ClassDraft())
        listNotes = []
        fillClasses()
        if let field = drafted.last?.name { field.window?.makeFirstResponder(field) }
    }

    @objc private func removeClass(_ sender: NSButton) {
        guard drafted.indices.contains(sender.tag) else { return }
        drafted.remove(at: sender.tag)
        fillClasses()
    }

    @objc private func pickFiles(_ sender: NSButton) {
        guard drafted.indices.contains(sender.tag) else { return }
        let draft = drafted[sender.tag]
        guard let url = pickFolder() else { return }
        draft.folder = url.path
    }

    @objc private func make() {
        guard !listsBusy, !drafted.isEmpty else { return }
        var s = Setup()
        s.useWordBank = true
        s.classes = drafted.map(\.setupClass)
        s = normalizedSetup(s)
        listsBusy = true
        show()
        makeLists(s) { [weak self] notes in
            guard let self else { return }
            self.listsBusy = false
            self.drafted = []
            self.listNotes = notes
            self.fillClasses()
        }
    }

    /// After Settings → Factory reset….
    func reset() {
        hostOpen = false
        hostTyped = nil
        hostField.abortEditing()
        wakeProblem = ""
        drafted = []
        listNotes = []
        fillClasses()
    }
}

// MARK: - self-test

extension MoreSettings {
    /// Each choice as a person makes it, with stand-ins for this Mac: more.txt has a line per check, and there are pictures.
    static func selftest(_ out: URL) {
        var saved: Setup? = Setup(), asked: [String] = [], lines: [String] = []
        var service: CloudStore = .empty, accurate = "cohere2", wakes: Bool? = false, refused = "", waiting: ((String) -> Void)?
        var cleared = false, holdLists: (([String]) -> Void)?, listed: Setup?
        let groq = CloudClient(id: "groq", name: "Groq", kind: "openai", baseURL: "", model: "whisper-large-v3", language: "")
        let more = MoreSettings(), page = PageView()
        more.load = { saved }
        more.apply = { change, wakes in
            guard var s = saved else { return }
            change(&s)
            saved = s
            asked.append("save" + (wakes.map { $0 ? " wake" : " no wake" } ?? ""))
        }
        more.applyTimes = { times in
            asked.append("times \(times)")
            saved?.schedule = times
            cleared = false
        }
        more.onWake = { on, done in
            asked.append(on ? "wake" : "don't wake")
            waiting = { wrong in if wrong.isEmpty { wakes = on }; done(wrong) }
            if refused != "wait" { waiting?(refused) }
        }
        more.readWake = { $0(wakes) }
        more.cloudClients = { service }
        more.accurateModel = { _ in accurate }
        more.claudeState = { (sort: false, notes: true) }
        more.claudeCLI = { "/usr/bin/true" }
        more.scheduleCleared = { cleared }
        more.pickFolder = { URL(fileURLWithPath: "/Users/Shared/Physics") }
        more.makeLists = { s, done in listed = s; holdLists = done }

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 1120), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        page.scroll.frame = NSRect(x: 0, y: 0, width: 700, height: 1120)
        window.contentView = page.scroll
        more.build(in: page)

        func check(_ name: String, _ ok: Bool) {
            let said = ["Draft", "Accurate pass", "When this Mac is asleep"].map { more.about[$0]?.stringValue ?? "?" }
            lines.append("\(ok ? "ok" : "FAILED") \(name)\(ok ? "" : ": \(asked) \(said)")")
        }
        func says(_ row: String, _ text: String) -> Bool { more.about[row]?.stringValue.contains(text) == true }
        func pick(_ popup: NSPopUpButton, _ title: String) {
            popup.selectItem(withTitle: title)
            popup.sendAction(popup.action, to: popup.target)
        }
        func type(_ field: NSTextField, _ text: String) {
            field.stringValue = text
            more.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        }
        func start(_ change: (inout Setup) -> Void = { _ in }) {
            var s = Setup()
            s.completed = true
            change(&s)
            (saved, asked, service, accurate, wakes, refused, waiting, cleared) = (s, [], .empty, "cohere2", false, "", nil, false)
            more.reset()
        }
        let sleep = "When this Mac is asleep", host = "Accurate pass"

        // Before Set up… is finished.
        more.reset()
        let all = [more.whenPopup, more.hostPopup, more.sleepPopup, more.timesPopup, more.hostField, more.sortSwitch, more.notesSwitch, more.addButton] as [NSControl]
        check("nothing can be changed before Set up… is finished", all.allSatisfy { !$0.isEnabled } && more.transcriptionNote.stringValue.hasPrefix("Finish Set up… below first."))
        start()
        check("then all of it can", all.allSatisfy(\.isEnabled) && more.transcriptionNote.stringValue.contains("can start over"))

        // When the draft is written.
        for (i, id) in When.ids.enumerated().reversed() {
            pick(more.whenPopup, When.titles[i])
            check("Draft: \(id)", saved?.when == id && asked.last == "save" && more.whenPopup.indexOfSelectedItem == i)
        }

        // The machine.
        start()
        pick(more.hostPopup, elsewhere)
        check("Another machine changes nothing without a login", asked.isEmpty && !more.hostField.isHidden && says(host, "Type its SSH login"))
        more.sync()
        check("and stays picked over a refresh", more.hostPopup.titleOfSelectedItem == elsewhere)
        type(more.hostField, "me@gpu; rm")
        more.saveHost()
        check("what is no login is not saved, and stays in the field", asked.isEmpty && more.hostField.stringValue == "me@gpu; rm" && says(host, "That is no SSH login yet."))
        type(more.hostField, " lab@gpu ")
        check("a login waits for Return", asked.isEmpty && says(host, "Press Return to use lab@gpu."))
        more.saveHost()
        check("then it is saved, without the spaces", saved?.host == "lab@gpu" && asked == ["save"] && says(host, "copied to lab@gpu over SSH"))
        check("a machine works by day, so no wake is offered", more.sleepPopup.isHidden && says(sleep, "lab@gpu runs the accurate pass whenever a draft is ready."))
        more.saveHost()
        check("leaving the field again saves nothing", asked == ["save"])
        service = CloudStore(draft: nil, accurate: groq.id, clients: [groq])
        more.sync()
        check("with a cloud client nothing is sent to the machine", says(host, "Groq makes the accurate version, so nothing is sent to lab@gpu."))
        pick(more.hostPopup, here)
        check("This Mac takes the machine away", saved?.host == "" && more.hostField.isHidden)
        check("a cloud client needs no other machine, and no wake", says(host, "Groq makes the accurate version, without another machine.")
              && more.sleepPopup.isHidden && says(sleep, "Nothing has to run overnight."))
        accurate = "off"
        service = .empty
        more.sync()
        check("without an accurate pass there is nothing to send", more.hostPopup.isHidden && says(host, "so there is nothing to send to another machine.") && more.sleepPopup.isHidden)
        start { $0.when = "overnight"; $0.host = "lab@gpu" }
        check("a draft that waits for the night offers the wake", !more.sleepPopup.isHidden && more.sleepPopup.itemTitles == [sleeps, MoreSettings.wakes])

        // The wake.
        start()
        refused = "wait"
        pick(more.sleepPopup, MoreSettings.wakes)
        check("a wake waits for the password", asked == ["wake"] && saved?.overnight == "leave" && !more.sleepPopup.isEnabled)
        more.sync()
        check("and a refresh leaves it standing", more.sleepPopup.titleOfSelectedItem == MoreSettings.wakes)
        waiting?("")
        check("then it is saved", asked == ["wake", "save wake"] && saved?.overnight == "wake" && more.sleepPopup.isEnabled && says(sleep, "This Mac wakes every night."))
        pick(more.sleepPopup, MoreSettings.wakes)
        check("the same choice asks for nothing", asked.count == 2)
        refused = "cancelled"
        pick(more.sleepPopup, sleeps)
        check("without the password the wake stays", saved?.overnight == "wake" && more.sleepPopup.titleOfSelectedItem == MoreSettings.wakes
              && says(sleep, "The wake was not removed, because macOS did not get your password."))
        pick(more.sleepPopup, drafts)
        check("Fast drafts only counts without it", saved?.overnight == "skip" && wakes == true && more.sleepPopup.titleOfSelectedItem == drafts && says(sleep, "This Mac still wakes at 1:30."))
        refused = ""
        pick(more.sleepPopup, drafts)
        check("and once more removes the wake", wakes == false && saved?.overnight == "skip" && !says(sleep, "still wakes"))
        refused = "pmset failed"
        pick(more.sleepPopup, MoreSettings.wakes)
        check("a wake that failed says why, and the choice goes back", saved?.overnight == "skip" && more.sleepPopup.titleOfSelectedItem == drafts && says(sleep, "The wake was not set: pmset failed."))
        start { $0.host = "lab@gpu"; $0.overnight = "wake" }
        wakes = true
        more.sync()
        pick(more.sleepPopup, sleeps)
        check("a wake without a use can be removed", asked == ["don't wake", "save no wake"] && wakes == false && more.sleepPopup.isHidden)

        // Claude.
        start()
        check("the switches show what the jobs do, until they are touched", more.sortSwitch.state == .off && more.notesSwitch.state == .on && saved?.claudeNotes == nil)
        more.sortSwitch.state = .on
        more.flipClaude(more.sortSwitch)
        check("one switch leaves the other alone", saved?.claudeSort == true && saved?.claudeNotes == nil && asked == ["save"])
        more.notesSwitch.state = .off
        more.flipClaude(more.notesSwitch)
        check("off is saved as off", saved?.claudeNotes == false && more.notesSwitch.state == .off)

        // Classes.
        for (i, id) in Times.ids.enumerated().reversed() {
            pick(more.timesPopup, Times.titles[i])
            check("Class times: \(id)", asked.last == "times \(id)" && more.timesPopup.indexOfSelectedItem == i)
        }
        cleared = true
        more.sync()
        check("after Clear schedule there are none yet", more.timesPopup.titleOfSelectedItem == "Not yet")
        more.addClass()
        check("a list needs a class", !more.makeButton.isEnabled)
        type(more.drafted[0].name, "Physics")
        type(more.drafted[0].match, "PHYS110")
        more.pickFiles(more.drafted[0].pick)
        more.addClass()
        type(more.drafted[1].name, "a/b")
        check("a name that can be no file is not taken", !more.makeButton.isEnabled)
        more.removeClass(more.drafted[1].remove)
        check("the first class keeps what was typed", more.drafted.count == 1 && more.drafted[0].name.stringValue == "Physics" && more.makeButton.isEnabled)
        for dark in [false, true] { dumpWindowImage(window, out.appendingPathComponent("more-settings\(dark ? "-dark" : "").png"), dark: dark) }
        more.make()
        check("the files are read once", !more.makeButton.isEnabled && more.makeButton.title == "Reading…"
              && listed?.classes.map { [$0.name, $0.match, $0.folder] } == [["Physics", "PHYS110", "/Users/Shared/Physics"]])
        holdLists?(["Physics: 12 words."])
        check("then the row says what came of it", more.drafted.isEmpty && says("Word lists from course files", "Physics: 12 words.") && more.addButton.isEnabled)

        try? lines.joined(separator: "\n").write(to: out.appendingPathComponent("more.txt"), atomically: true, encoding: .utf8)
    }
}

extension MoreSettings {
    /// The same card on an Intel Mac: more-intel.txt.
    static func selftestIntel(_ out: URL) {
        var saved = Setup(), asked: [String] = [], lines: [String] = []
        saved.completed = true
        saved.fastModel = "v2"
        saved = onThisKindOfMac(saved)
        saved.accurateModel = "off"
        let more = MoreSettings(), page = PageView()
        more.load = { saved }
        more.apply = { change, _ in change(&saved); saved = normalizedSetup(saved); asked.append("save") }
        more.readWake = { $0(saved.overnight == "wake") }
        more.onWake = { on, done in asked.append(on ? "wake" : "don't wake"); done("") }
        more.cloudClients = { .empty }
        more.accurateModel = { $0.accurateModel }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 1120), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        page.scroll.frame = NSRect(x: 0, y: 0, width: 700, height: 1120)
        window.contentView = page.scroll
        more.build(in: page)
        func check(_ name: String, _ ok: Bool) { lines.append("\(ok ? "ok" : "FAILED") \(name)\(ok ? "" : ": \(asked) \(more.about.mapValues(\.stringValue))")") }
        func says(_ row: String, _ text: String) -> Bool { more.about[row]?.stringValue.contains(text) == true }
        let sleep = "When this Mac is asleep", host = "Accurate pass"
        check("when it transcribes is a statement, not a menu", more.whenPopup.superview == nil && more.about["Draft"] == nil && says(atNight, "transcribes at night, between"))
        check("no pass on this Mac is offered", more.hostPopup.itemTitles == ["None", elsewhere] && more.hostPopup.titleOfSelectedItem == "None" && says(host, "is the only one"))
        check("the wake is, and Fast drafts only is not", more.sleepPopup.itemTitles == [sleeps, wakes] && !more.sleepPopup.isHidden && says(sleep, "A Mac that is asleep makes no transcripts."))
        check("study notes come from the only transcript", says("Write study notes", "The night's transcript goes to Claude Sonnet"))
        more.sleepPopup.selectItem(withTitle: wakes)
        more.pickSleep()
        check("the wake is saved", asked == ["wake", "save"] && saved.overnight == "wake" && says(sleep, "wakes every night at 1:30"))
        more.hostPopup.selectItem(withTitle: elsewhere)
        more.pickHost()
        more.hostField.stringValue = "lab@gpu"
        more.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: more.hostField))
        more.saveHost()
        check("another machine gets a model for its pass", saved.host == "lab@gpu" && saved.accurateModel == "cohere2" && says(host, "copied to lab@gpu"))
        more.hostPopup.selectItem(withTitle: "None")
        more.pickHost()
        check("and None ends it", saved.host == "" && saved.accurateModel == "off" && saved.when == "overnight" && says(host, "is the only one"))
        try? lines.joined(separator: "\n").write(to: out.appendingPathComponent("more-intel.txt"), atomically: true, encoding: .utf8)
    }
}

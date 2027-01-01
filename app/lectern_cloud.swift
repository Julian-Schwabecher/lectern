// Lectern Cloud: drafts made on a rented GPU, for an account that is a number with compute time on it. Here it is an
// ordinary cloud client (cloud_clients.swift) with a card of its own on the Models page. The pipeline knows its server
// by the model's name, and sends it a recording whole (takes_whole in cloud_clients.py).
import Cocoa

let lecternCloudAddress = "https://cloud.j.schwabecher.com/v1"
let lecternCloudModel = "lectern-cloud"
/// Where compute time is sold. Nowhere yet, and until there is a page the card has no Buy time button.
let lecternCloudShop: URL? = nil
/// What its model knows, as in cloud_clients.py.
let lecternCloudLanguages: Set<String> = ["ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh"]

/// Also one that was added by hand, as a custom server.
func isLecternCloud(_ client: CloudClient) -> Bool {
    client.kind == "openai" && client.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lecternCloudModel
}

extension CloudStore {
    /// The account the card shows. A second one stays in the list of cloud clients.
    var lecternCloud: CloudClient? { clients.first(where: isLecternCloud) }
}

struct LecternCloudTime: Equatable {
    var days: Double
    var hours: Double
    var ended: Bool { days <= 0 || hours <= 0 }

    var words: String {
        if ended { return "No compute time left" }
        let whole = Int(days)
        let long = whole == 0 ? "Less than a day" : whole == 1 ? "1 day" : "\(whole) days"
        return "\(long) left, for \(hours < 0.1 ? "a few minutes" : String(format: "%.1f hours", hours)) of recordings"
    }
}

enum LecternCloudAnswer: Equatable {
    case time(LecternCloudTime)
    case unknownNumber
    case noAnswer
}

/// The 16 digits of an account number, however they were typed or pasted. nil if it isn't one.
func lecternCloudNumber(_ typed: String) -> String? {
    let kept = typed.filter { !$0.isWhitespace && $0 != "-" }
    return kept.count == 16 && kept.allSatisfy { $0.isASCII && $0.isNumber } ? kept : nil
}

/// What the server says is left on an account. Answers on the main thread.
func askLecternCloud(_ number: String, at address: String, done: @escaping (LecternCloudAnswer) -> Void) {
    guard let url = URL(string: address.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/account") else { return done(.noAnswer) }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
    request.setValue("Lectern", forHTTPHeaderField: "User-Agent")
    request.setValue("Bearer \(number)", forHTTPHeaderField: "Authorization")
    URLSession.shared.dataTask(with: request) { data, response, _ in
        struct Left: Decodable { let days_left: Double; let hours_of_sound_left: Double }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let left = data.flatMap { try? JSONDecoder().decode(Left.self, from: $0) }
        let answer: LecternCloudAnswer = status == 401 ? .unknownNumber
            : status == 200 ? left.map { .time(.init(days: $0.days_left, hours: $0.hours_of_sound_left)) } ?? .noAnswer : .noAnswer
        DispatchQueue.main.async { done(answer) }
    }.resume()
}

/// Saves the account. Drafts go there from now on if there is time for them and no other client makes them.
func addLecternCloud(_ number: String, at address: String, time: LecternCloudTime) {
    let client = CloudClient(id: newCloudClientID(), name: "Lectern Cloud", kind: "openai", baseURL: address,
                             model: lecternCloudModel, language: "en", check: "ok", checkDetail: nil)
    saveCloudClient(client, key: number)
    if !time.ended, loadCloudStore().draft == nil { assignCloudClient(role: "draft", id: client.id) }
}

final class LecternCloudCard: NSObject {
    /// Hidden while it is being tested. A tester turns it on with
    /// `defaults write com.julian.lectern lecternCloudShown -bool YES` and opens Lectern again.
    /// Someone who has an account sees it either way. Read once, as the page is built once.
    private(set) lazy var shown = UserDefaults.standard.bool(forKey: "lecternCloudShown") || loadCloudStore().lecternCloud != nil
    let view = CardView()
    let note = wrappingLabel(" ", size: 11, color: .secondaryLabelColor)
    /// The clients changed, so the rest of the Models page has to follow.
    var onChange: () -> Void = {}
    /// Where a new account is looked up. Only a test has another server.
    var address = lecternCloudAddress

    private let field = NSTextField()
    private var busy = false
    private var problem = ""
    private var answer: LecternCloudAnswer?
    private var asked: (number: String, at: Date)?

    override init() {
        super.init()
        field.placeholderString = "0000 0000 0000 0000"
        field.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        field.setAccessibilityLabel("Lectern Cloud account number")
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: 180).isActive = true
        field.target = self
        field.action = #selector(connectTyped)
        (field.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = false
    }

    func fill() {
        let store = loadCloudStore()
        guard let client = store.lecternCloud else {
            // A redraw while someone types would take the field away from them.
            if field.currentEditor() != nil, field.window != nil, !busy, problem.isEmpty { return }
            return fillWithout()
        }
        view.removeAllRows()
        let drafts = store.draft == client.id
        let number = loadCloudKeys()[client.id] ?? ""
        let ended = { if case .time(let t) = answer { return t.ended } else { return false } }()
        let title: String = {
            switch answer {
            case .time(let t): return t.words
            case .unknownNumber: return "The server doesn't know this account number"
            case .noAnswer: return "The time left can't be read just now"
            case nil: return "Checking the time left…"
            }
        }()
        let waits = drafts && (ended || answer == .unknownNumber)
        var buttons: [NSView] = []
        if lecternCloudShop != nil { buttons.append(glassButton("Buy time", role: ended ? .primary : .normal, size: .small, target: self, action: #selector(buy))) }
        buttons += [glassButton("Copy number", size: .small, target: self, action: #selector(copyNumber)),
                    glassButton("Remove", role: .remove, size: .small, target: self, action: #selector(remove))]
        view.add(formRow(title, subtitle: waits ? "New recordings wait in the Inbox until the account has time, or until you turn off the switch below."
                                                 : "Account number ending in \(number.suffix(4))",
                         icon: IconTile(waits ? "exclamationmark.triangle.fill" : "clock.fill", color: waits ? .systemOrange : .systemBlue),
                         accessory: hstack(buttons, spacing: 8)), separatorInset: 48)
        let toggle = NSSwitch()
        toggle.state = drafts ? .on : .off
        toggle.target = self
        toggle.action = #selector(switchDrafts(_:))
        let what = intelMac ? "transcripts" : "drafts"
        toggle.setAccessibilityLabel("Make \(what) with Lectern Cloud")
        view.add(formRow("Make \(what) with Lectern Cloud", subtitle: "Off means that this Mac makes them, or another client you picked.",
                         icon: IconTile("hare.fill", color: .systemTeal), accessory: toggle), separatorInset: 48)
        note.stringValue = "\(Self.sent) Save your account number somewhere: it is the only way to your compute time, and a lost one can't be recovered."
    }

    private func fillWithout() {
        view.removeAllRows()
        let button = glassButton(busy ? "Checking…" : "Connect", role: .primary, size: .small, target: self, action: #selector(connectTyped))
        button.isEnabled = !busy
        field.isEnabled = !busy
        var controls: [NSView] = [field, button]
        if lecternCloudShop != nil { controls.append(glassButton("Buy time", size: .small, target: self, action: #selector(buy))) }
        view.add(formRow("Account number", subtitle: problem.isEmpty ? "Makes your \(intelMac ? "transcripts" : "drafts") on a fast computer instead of this Mac." : problem,
                         icon: IconTile(problem.isEmpty ? "bolt.fill" : "exclamationmark.triangle.fill", color: problem.isEmpty ? .systemBlue : .systemOrange),
                         accessory: hstack(controls, spacing: 8)), separatorInset: 48)
        note.stringValue = (lecternCloudShop == nil ? "Lectern Cloud is being tested, and compute time can't be bought yet. " : "") + Self.sent
    }

    private static let sent = "Once connected, each new recording is sent to Lectern Cloud, and from there to a GPU rented from Runpod. Speaker labels stay on this Mac. Check your school's rules before sending a lecture off this Mac."

    /// The page is being looked at: reads the time left, unless that was less than a minute ago.
    func look() {
        guard shown, let client = loadCloudStore().lecternCloud, let number = loadCloudKeys()[client.id], !number.isEmpty else { return }
        if let asked, asked.number == number, Date().timeIntervalSince(asked.at) < 60 { return }
        if asked?.number != number { answer = nil }
        asked = (number, Date())
        askLecternCloud(number, at: client.baseURL) { [weak self] answer in
            guard let self, self.asked?.number == number else { return }
            self.answer = answer
            self.fill()
        }
    }

    @objc private func connectTyped() { connect(field.stringValue) }

    func connect(_ typed: String) {
        guard !busy else { return }
        guard let number = lecternCloudNumber(typed) else {
            problem = "An account number has 16 digits."
            return fill()
        }
        busy = true
        problem = ""
        fill()
        askLecternCloud(number, at: address) { [weak self] answer in
            guard let self else { return }
            self.busy = false
            switch answer {
            case .unknownNumber: self.problem = "There is no account with this number."
            case .noAnswer: self.problem = "Lectern Cloud can't be reached. Try again in a moment."
            case .time(let time):
                addLecternCloud(number, at: self.address, time: time)
                self.answer = answer
                self.asked = (number, Date())
                self.field.stringValue = ""
            }
            self.fill()
            self.onChange()
        }
    }

    @objc private func switchDrafts(_ sender: NSSwitch) {
        guard let client = loadCloudStore().lecternCloud else { return }
        assignCloudClient(role: "draft", id: sender.state == .on ? client.id : nil)
        fill()
        onChange()
    }

    @objc private func copyNumber() {
        guard let client = loadCloudStore().lecternCloud, let number = loadCloudKeys()[client.id] else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(number, forType: .string)
    }

    @objc private func remove() {
        guard let client = loadCloudStore().lecternCloud else { return }
        let alert = NSAlert()
        alert.messageText = "Remove Lectern Cloud?"
        alert.informativeText = "This Mac makes your drafts again. The time left stays on the account, but Lectern forgets its number, and a lost number can't be recovered. Copy it first."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        removeCloudClient(client.id)
        answer = nil
        asked = nil
        fill()
        onChange()
    }

    @objc private func buy() { if let lecternCloudShop { NSWorkspace.shared.open(lecternCloudShop) } }

    /// For a test: runs the main loop until the server has answered.
    fileprivate func settle() {
        let end = Date().addingTimeInterval(20)
        while busy, Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }
}

/// `--selftest-lectern-cloud <server> <number> <folder>`: types the number into the card, and writes what was saved.
/// The card then goes on in the window whose Models page is written to the same folder.
func selftestLecternCloud(_ card: LecternCloudCard, server: String, number: String, folder: URL) {
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    card.address = server
    card.connect(number)
    card.settle()
    let store = loadCloudStore()
    let client = store.lecternCloud
    let lines = ["saved: \(client.map { "\($0.name) \($0.kind) \($0.model)" } ?? "nothing")",
                 "key: \(client.flatMap { loadCloudKeys()[$0.id] } ?? "none")",
                 "draft: \(cloudClient(id: store.draft)?.name ?? "this Mac")",
                 "accurate: \(cloudClient(id: store.accurate)?.name ?? "this Mac")"]
    try? lines.joined(separator: "\n").write(to: folder.appendingPathComponent("saved.txt"), atomically: true, encoding: .utf8)
}

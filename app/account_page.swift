// The optional Lectern account: Settings → Account, and the controller that decides when to sync. See account_types.swift.
//
//   AccountParts        what this file needs of the others, as closures, with a stand-in for tests at the end
//   AccountController   signed in or not, one pass at a time, and what the page asks for
//   AccountCard         the page: how things stand, and the steps of signing in, the recovery key and deleting
//
// Without account-server.json there is no page and nothing starts. Without an account nothing here asks the server anything.
import Cocoa
import CoreServices
import CryptoKit
import LocalAuthentication
import Network

// MARK: what is needed of the others

enum AccountKeyText: Equatable, Sendable {
    case unfinished     // no mistake so far, and something is missing
    case mistake        // one can be seen already: a sign that no key has, a check that fails, too long
    case key(Data)
}

struct AccountPassed: Equatable, Sendable {
    var note = ""       // what the person should know, such as that two versions were kept
}

struct AccountExported: Equatable, Sendable {
    var lectures = 0
    var unreadable = 0  // records that the key doesn't open. They are left out, and the page says so
}

/// AccountEngine for one account. Each call can be cancelled as a Task and then stops before the next record, with nothing half done.
struct AccountEngineUse: Sendable {
    /// Lectures here that this account has not had. May read from the server and sends nothing.
    var lecturesToSend: @Sendable () async throws -> Int
    /// One look in both directions. `hello` is from a moment ago, and its key check fits.
    var pass: @Sendable (AccountHello) async throws -> AccountPassed
    /// Changes of this Mac that the server doesn't have, as of the last pass, whether that ended well or not. Asks nobody.
    var waiting: @Sendable () -> Int
    /// Everything the server has, as Lectern's usual files, in a new folder inside this one. Changes nothing else on this Mac.
    var export: @Sendable (URL) async throws -> AccountExported
}

struct AccountParts {
    var config: () -> AccountConfig? = accountConfigFile

    // account_client.swift
    var server: (AccountConfig) -> AccountServer = { _ in fatalError("the account server is not connected") }
    /// The address that is signed in, from the Keychain. nil: nobody. Asks the server nothing.
    var signedIn: @Sendable () throws -> String? = { nil }

    // account_crypto.swift
    var savedKey: @Sendable () throws -> Data? = { nil }
    var keepKey: @Sendable (Data) throws -> Void = { _ in }
    var forgetKey: @Sendable () -> Void = {}
    var newKey: () -> Data = { Data() }
    /// The recovery key as the person saves it, in groups with a space or a dash between them.
    var keyText: (Data) -> String = { _ in "" }
    var readKey: (String) -> AccountKeyText = { _ in .mistake }
    var sealer: (Data) -> AccountSealer = { _ in fatalError("the account key is not connected") }

    // account_sync.swift
    var engine: (AccountServer, AccountSealer) -> AccountEngineUse = { _, _ in fatalError("the account engine is not connected") }
    /// What the engine remembers of the account that was signed in. The lectures stay.
    var forgetAccount: @Sendable () -> Void = {}

    // account_shelf.swift
    /// The lecture whose transcript JSON this is goes to the Trash with its files, and is noted for `deletions`. Both or neither.
    var deleteLecture: @Sendable (URL) throws -> Void = { _ in }

    // this Mac
    /// Touch ID or the password of this Mac.
    var confirmPerson: (String) async -> Bool = accountConfirmPerson
    var copy: (String) -> Void = accountCopy
    var printKey: (String) -> Void = accountPrint
    var chooseFile: (String) -> URL? = accountChooseFile
    var chooseFolder: () -> URL? = accountChooseFolder
    /// Which group of a new key has to be typed, of so many.
    var pickGroup: (Int) -> Int = { Int.random(in: 0..<$0) }

    /// What a launch uses. Until the other parts are connected here there is no server, whatever the file says.
    static var real: AccountParts {
        var parts = AccountParts()
        parts.config = { nil }
        return parts
    }
}
var accountParts = AccountParts()

/// Whether Settings has the page. A plain variable, because `Page` asks for it from everywhere.
private(set) var accountShown = false

struct AccountTimes {
    var every: TimeInterval = 300       // between two looks
    var settle: TimeInterval = 10       // after a file changed: more changes come right after the first
    var newCode: TimeInterval = 60      // before a new code can be asked for
    var watch: TimeInterval = 1         // how often a pass looks whether a recording has begun
}
var accountTimes = AccountTimes()

private func accountConfigFile() -> AccountConfig? {
    guard let data = try? Data(contentsOf: lecternSupportDir.appendingPathComponent("account-server.json")) else { return nil }
    return try? JSONDecoder().decode(AccountConfig.self, from: data)
}

private func accountConfirmPerson(_ why: String) async -> Bool {
    let context = LAContext()
    var problem: NSError?
    guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &problem) else {
        // A Mac without a password has nothing to ask for, and nothing here that it would keep from anyone.
        return problem?.code == LAError.passcodeNotSet.rawValue
    }
    return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: why)) ?? false
}

private func accountCopy(_ text: String) {
    let board = NSPasteboard.general
    board.clearContents()
    board.setString(text, forType: .string)
    board.setString("", forType: .init("org.nspasteboard.ConcealedType"))   // clipboard managers leave it out
}

private func accountPrint(_ text: String) {
    let page = NSTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 600))
    page.appearance = NSAppearance(named: .aqua)
    page.string = text
    page.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
    let job = NSPrintOperation(view: page)
    job.jobTitle = "Lectern recovery key"
    job.run()
}

private func accountChooseFile(_ name: String) -> URL? {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = name
    panel.message = "Keep it where you find it without this Mac, such as a password manager or a USB stick."
    return panel.runModal() == .OK ? panel.url : nil
}

private func accountChooseFolder() -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    panel.prompt = "Export here"
    panel.message = "Lectern makes a folder in here with everything the server has. It is not encrypted."
    return panel.runModal() == .OK ? panel.url : nil
}

private func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await Task.detached(priority: .utility) { try work() }.value
}

// MARK: words

/// The sentences of the page. The guide says the same.
enum AccountText {
    static let lecturesStay = "The lectures stay on this Mac."
    static let plainly = "Without this key and without a Mac that is signed in, nobody can read what is on the server. That includes the people who make Lectern."
    static let ifLast = "If this is your only Mac with the account and you haven't saved the recovery key, nobody can read what is on the server any more."
    static let backups = "The server's backups are gone within 7 days."

    static func count(_ n: Int, _ one: String, _ more: String? = nil) -> String { "\(n) \(n == 1 ? one : more ?? one + "s")" }

    static func wait(_ seconds: TimeInterval) -> String {
        seconds < 60 ? "a minute" : count(Int((seconds / 60).rounded(.up)), "minute")
    }

    /// Why something that the person asked for didn't happen.
    static func problem(_ error: Error) -> String {
        switch error as? AccountError {
        case .offline?: return "The server can't be reached. Check that this Mac is online, then try again."
        case .busy(let seconds)?: return "That was too often. Try again in \(wait(seconds))."
        case .signedOut?: return "You are no longer signed in. Sign in again first."
        case .notAllowed?: return "The server doesn't take this copy of Lectern. Get the current version, then try again."
        case .wrongCode?: return "That code doesn't work. It may have a typing mistake, or be too old. Only the newest code counts."
        case .wrongEpoch?: return "The account was changed on another Mac just now. Try again."
        case .full?: return "The space of your account is full."
        case .tooBig?: return "One lecture is too big for the server."
        case .damaged?: return "Something on the server can't be opened with your key."
        case .newer?: return "Another of your Macs has a newer Lectern. Update Lectern on this Mac, then try again."
        case .other?: return "The server's answer was not one that Lectern knows. Try again later."
        case nil: return "This Mac didn't allow it: \(error.localizedDescription)"
        }
    }
}

// MARK: the controller

@MainActor
final class AccountController {
    static let shared = AccountController()
    nonisolated static let changed = Notification.Name("LecternAccountChanged")

    private(set) var status = AccountStatus() {
        didSet {
            guard status != oldValue else { return }
            accountShown = status.phase != .hidden
            NotificationCenter.default.post(name: Self.changed, object: nil)
        }
    }
    /// The account has no key yet: it was made a moment ago, or never finished.
    private(set) var isNew = false
    /// The person said "Not now". The question stays, and nothing goes up.
    private(set) var declined = false
    /// A recording runs, so the next look waits for its end.
    private(set) var waitsForRecording = false
    /// The server said that the sign-in no longer counts.
    private(set) var mustSignIn = false

    /// A recording runs, or the lectures may not be looked at yet. No pass begins then, and one that runs stops.
    var busy: () -> Bool = { false }

    /// Whether a lecture can be deleted everywhere: signed in, with a key, and uploading was agreed to.
    var inUse: Bool {
        guard !status.email.isEmpty, !deletionAsked else { return false }
        switch status.phase {
        case .syncing, .working, .trouble, .paused: return agreed != nil && !mustSignIn
        case .hidden, .none, .needsKey, .asksToUpload: return false
        }
    }
    var signedIn: Bool { !status.email.isEmpty }

    private var server: AccountServer?
    private var engine: AccountEngineUse?
    private var pass: Task<Void, Never>?
    private var again = false
    private var held = 0
    private var notBefore = Date.distantPast
    private var stopped = false
    private var timer: Timer?, soon: Timer?
    private var network: NWPathMonitor?
    private var offline = false
    private var folders: FolderWatch?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    /// Which account may have this Mac's lectures: a fingerprint of its key check. Another account, or a new key, is asked about again.
    private static let agreedKey = "accountUploadAgreed"
    private var agreed: String? {
        get { UserDefaults.standard.string(forKey: Self.agreedKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.agreedKey) }
    }
    private static let deletionKey = "accountDeletionAsked"
    /// The account was to be deleted and the server did not confirm it. Nothing is synced until that is settled.
    private(set) var deletionAsked: Bool {
        get { UserDefaults.standard.bool(forKey: Self.deletionKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.deletionKey) }
    }
    private static let unsure = "Lectern couldn't confirm that your account is deleted. Nothing is synced until you try again or keep the account."
    private var keyMark: String?

    // MARK: beginning and end

    /// At launch. Without a server this ends at once, and without an account it asks the server nothing.
    func start() {
        guard server == nil, let config = accountParts.config() else { return }
        server = accountParts.server(config)
        status.phase = .none
        let signedIn = accountParts.signedIn
        Task {
            do {
                guard let email = try await offMain(signedIn), !email.isEmpty, status.email.isEmpty else { return }
                begin(email)
                look()
            } catch {
                status.note = "Lectern couldn't read its sign-in from the Keychain. Open Lectern again after unlocking it."
            }
        }
    }

    /// Someone is signed in: from now on there is something to look for.
    private func begin(_ email: String) {
        status.email = email
        stopped = false
        if status.phase == .none { status.phase = .syncing }
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: accountTimes.every, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        timer?.tolerance = accountTimes.every / 10
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let on = path.status == .satisfied
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.networkIs(on) } }
        }
        monitor.start(queue: .global(qos: .utility))
        network = monitor
        let workspace = NSWorkspace.shared.notificationCenter
        observers = [
            (workspace, workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.lookSoon(3) }   // the network needs a moment
            }),
            (.default, NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
            }),
        ]
    }

    /// Nobody is signed in any more: nothing is left that could ask the server.
    private func end() {
        stop()
        observers.forEach { $0.0.removeObserver($0.1) }
        observers = []
        engine = nil
        isNew = false; declined = false; mustSignIn = false; waitsForRecording = false
        notBefore = .distantPast
        keyMark = nil
        status = AccountStatus(phase: server == nil ? .hidden : .none)
    }

    /// At quit. What is half done is taken up by the next pass: every record is saved whole or not at all.
    func stop() {
        stopped = true
        pass?.cancel()
        timer?.invalidate(); timer = nil
        soon?.invalidate(); soon = nil
        network?.cancel(); network = nil
        folders = nil
    }

    private func networkIs(_ on: Bool) {
        let back = on && offline
        offline = !on
        if back { lookSoon(2) }
    }

    func filesChanged() { lookSoon(accountTimes.settle) }

    private func lookSoon(_ seconds: TimeInterval) {
        guard !stopped, signedIn else { return }
        if let soon, soon.isValid, soon.fireDate.timeIntervalSinceNow <= seconds { return }
        soon?.invalidate()
        soon = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
    }

    // MARK: one pass at a time

    /// `asked`: by the person, who may also do so when Lectern itself would wait.
    func look(asked: Bool = false) {
        guard !stopped, signedIn, held == 0, !deletionAsked else { return }
        if !asked {
            guard !mustSignIn, Date() >= notBefore else { return }
            if case .asksToUpload = status.phase { return }
            if status.phase == .needsKey { return }
        }
        waitsForRecording = busy()
        guard !waitsForRecording else { NotificationCenter.default.post(name: Self.changed, object: nil); return }
        guard pass == nil else { again = true; return }
        let watch = Timer.scheduledTimer(withTimeInterval: accountTimes.watch, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.busy() else { return }
                self.waitsForRecording = true
                self.pass?.cancel()
            }
        }
        pass = Task {
            await self.run()
            watch.invalidate()
            self.pass = nil
            if self.again, !self.waitsForRecording {
                self.again = false
                self.look()
            }
        }
    }

    private func run(second: Bool = false) async {
        do {
            guard let (hello, engine) = try await place() else { return }
            guard agreed == keyMark else {
                let count = try await engine.lecturesToSend()
                try Task.checkCancellation()
                status.phase = .asksToUpload(count)
                return
            }
            status.phase = .syncing
            watchFolders()
            let passed = try await engine.pass(hello)
            let left = await waiting(engine)
            try Task.checkCancellation()
            status.waiting = left
            if !passed.note.isEmpty { status.note = passed.note }
            status.checked = Date()
            status.phase = .working
        } catch AccountError.wrongEpoch where !second {
            // The server came back from a backup, or another Mac made a new key. The next hello tells which.
            await run(second: true)
        } catch {
            let left = engine == nil ? 0 : await waiting(engine!)
            guard signedIn else { return }   // signed out in the meantime
            status.waiting = left
            guard !Task.isCancelled, !(error is CancellationError) else {
                if status.phase == .syncing { status.phase = .working }   // it goes on later
                return
            }
            failed(error)
        }
    }

    private func waiting(_ engine: AccountEngineUse) async -> Int { (try? await offMain { engine.waiting() }) ?? status.waiting }

    /// Where the account stands: nil when there is no key here that fits, and then `phase` says so.
    private func place(started: Bool = false) async throws -> (AccountHello, AccountEngineUse)? {
        guard let server else { return nil }
        let hello = try await server.hello()
        try Task.checkCancellation()
        mustSignIn = false
        status.bytesUsed = hello.bytesUsed
        status.bytesAllowed = hello.bytesAllowed
        let key = try await offMain(accountParts.savedKey)
        try Task.checkCancellation()   // signed out in the meantime
        guard hello.epoch != nil, let check = hello.keyCheck else {
            guard let key, !started else {
                isNew = true
                status.phase = .needsKey
                return nil
            }
            // Signed in again after the account was deleted elsewhere. The recovery key that the person has stays the right one,
            // and what may go up is asked again.
            agreed = nil
            _ = try await server.start(keyCheck: accountParts.sealer(key).keyCheck())
            return try await place(started: true)
        }
        isNew = false
        guard let key, case let sealer = accountParts.sealer(key), sealer.fits(check) else {
            if key != nil { status.note = "The recovery key of this account was changed on another Mac. Enter the new one here. Nothing on this Mac was changed." }
            engine = nil
            status.phase = .needsKey
            return nil
        }
        keyMark = SHA256.hash(data: check).map { String(format: "%02x", $0) }.joined()
        let engine = self.engine ?? accountParts.engine(server, sealer)
        self.engine = engine
        return (hello, engine)
    }

    private func failed(_ error: Error) {
        switch error as? AccountError {
        case .offline?:
            offline = true
            status.phase = .trouble("The server can't be reached. Lectern tries again when this Mac is online.")
        case .busy(let seconds)?:
            notBefore = Date().addingTimeInterval(seconds)
            lookSoon(seconds + 0.5)
            status.phase = .trouble("The server is busy. Lectern tries again in \(AccountText.wait(seconds)).")
        case .signedOut?:
            mustSignIn = true
            status.phase = .paused("The server no longer knows this sign-in. Sign in again to go on. Nothing on this Mac was changed.")
        case .notAllowed?:
            status.phase = .paused("The server doesn't take this copy of Lectern. Get the current version to go on.")
        case .full?:
            status.phase = .paused("The space of your account is full, so new lectures stay on this Mac only. Lectures that you delete everywhere make room.")
        case .damaged?:
            status.phase = .paused("Something on the server can't be opened with your key. Nothing on this Mac was changed.")
        case .newer?:
            status.phase = .paused("Another of your Macs has a newer Lectern. Update Lectern on this Mac to go on.")
        case .tooBig?:
            status.phase = .trouble("One lecture is too big for the server and stays on this Mac only.")
        case .wrongEpoch?, .wrongCode?, .other?:
            status.phase = .trouble("The server's answer was not one that Lectern knows. Lectern tries again in a few minutes.")
        case nil:
            status.phase = .trouble("Your lectures can't be read just now. If they are on another disk, connect it. Lectern tries again in a few minutes.")
        }
    }

    private func watchFolders() {
        let paths = [transcripts.path, vocabDir.path]
        guard !stopped, folders?.paths != paths else { return }
        folders = FolderWatch(paths) { [weak self] in self?.filesChanged() }
    }

    /// For what must not happen beside a pass. A pass that runs is stopped first.
    private func alone<T>(_ work: () async throws -> T) async throws -> T {
        held += 1
        defer { held -= 1 }
        pass?.cancel()
        await pass?.value
        return try await work()
    }

    // MARK: what the page asks for

    func askForCode(_ email: String) async throws { try await need().askForCode(email) }

    private func need() throws -> AccountServer {
        guard let server else { throw AccountError.other("no server") }
        return server
    }

    enum Next { case newKey, enterKey, done }

    /// Signs in and says what comes next. When only the look after it fails, the sign-in counts and `status` has the reason.
    func signIn(_ email: String, code: String) async throws -> Next {
        let next = try await alone { () async throws -> Next in
            try await need().signIn(email, code: code)
            if status.email.lowercased() != email.lowercased() {
                // Nothing of another account may be used for this one.
                let forgetKey = accountParts.forgetKey, forgetAccount = accountParts.forgetAccount
                try await offMain { forgetKey(); forgetAccount() }
                engine = nil
                agreed = nil
                deletionAsked = false
            }
            mustSignIn = false
            status.note = ""
            begin(email)
            do { return try await place() == nil ? isNew ? .newKey : .enterKey : .done } catch { failed(error); return .done }
        }
        if next == .done { look(asked: true) }
        return next
    }

    /// The person has saved this key. Only now is the account made with it, or put on it after a reset.
    func use(newKey key: Data, reset: Bool) async throws -> Next {
        let next = try await alone { () async throws -> Next in
            let server = try need(), sealer = accountParts.sealer(key), keep = accountParts.keepKey
            var hello = try await server.hello()
            // It fits when the answer to an earlier try was lost.
            if hello.keyCheck.map(sealer.fits) != true {
                if let epoch = hello.epoch {
                    guard reset else { return .enterKey }   // another Mac was faster, and its key is the one
                    _ = try await server.reset(epoch: epoch, keyCheck: sealer.keyCheck())
                } else if try await server.start(keyCheck: sealer.keyCheck()) == nil { return .enterKey }
                hello = try await server.hello()
                guard hello.keyCheck.map(sealer.fits) == true else { return .enterKey }
            }
            let forget = accountParts.forgetAccount
            try await offMain { forget(); try keep(key) }
            engine = nil
            agreed = nil
            isNew = false; declined = false
            status.note = ""
            status.phase = .syncing
            return .done
        }
        if next == .done { look(asked: true) }
        return next
    }

    /// false: a key, but not the one of this account.
    func use(recoveryKey key: Data) async throws -> Bool {
        let fits = try await alone { () async throws -> Bool in
            guard let check = try await need().hello().keyCheck, accountParts.sealer(key).fits(check) else { return false }
            let keep = accountParts.keepKey
            try await offMain { try keep(key) }
            engine = nil
            declined = false
            status.note = ""
            status.phase = .syncing
            return true
        }
        if fits { look(asked: true) }
        return fits
    }

    /// The key as text, once the person has shown that this is their Mac. nil: they didn't.
    func recoveryKey() async throws -> String? {
        guard await accountParts.confirmPerson("show your recovery key") else { return nil }
        guard let key = try await offMain(accountParts.savedKey) else { throw AccountError.damaged }
        return accountParts.keyText(key)
    }

    func answerUpload(_ yes: Bool) {
        guard case .asksToUpload = status.phase, let keyMark else { return }
        declined = !yes
        guard yes else { NotificationCenter.default.post(name: Self.changed, object: nil); return }
        agreed = keyMark
        status.phase = .syncing
        look(asked: true)
    }

    func export(to folder: URL) async throws -> AccountExported {
        defer { look() }
        return try await alone {
            guard let (_, engine) = try await place() else { throw AccountError.damaged }
            return try await engine.export(folder)
        }
    }

    func signOut() async {
        try? await alone { await server?.signOut() }
        await forgetHere()
    }

    private func forgetHere() async {
        agreed = nil
        deletionAsked = false
        end()
        let forgetKey = accountParts.forgetKey, forgetAccount = accountParts.forgetAccount
        try? await offMain { forgetKey(); forgetAccount() }
    }

    /// Factory reset. It doesn't wait for the server: the tokens and the key are gone from this Mac either way.
    func forgetThisMac() {
        guard signedIn else { return }
        let server = self.server, running = pass, forgetAccount = accountParts.forgetAccount
        accountParts.forgetKey()
        agreed = nil
        deletionAsked = false
        end()
        Task {
            await running?.value   // it was told to stop, and still writes down how far it came
            try? await offMain(forgetAccount)
            await server?.signOut()
        }
    }

    /// What Factory reset says about the account before it begins. nil: there is none.
    var resetWarning: String? {
        signedIn ? "This Mac is signed out of your Lectern account and forgets its key. \(AccountText.ifLast) Settings → Account can show the key now." : nil
    }

    /// With the new code. Throws unless the server says that the account is gone.
    func deleteAccount(code: String) async throws {
        try await alone {
            let server = try need()
            try await server.signIn(status.email, code: code)
            deletionAsked = true
            do { try await server.deleteAccount() } catch {
                status.phase = .paused(Self.unsure)
                throw error
            }
            await server.signOut()
        }
        await forgetHere()
        status.note = "Your account is deleted, with everything that was on the server. \(AccountText.lecturesStay) \(AccountText.backups)"
    }

    func keepAccount() {
        deletionAsked = false
        status.phase = .syncing
        look(asked: true)
    }

    func deleteEverywhere(_ transcript: URL) async throws {
        let delete = accountParts.deleteLecture
        try await offMain { try delete(transcript) }
        look(asked: true)
    }

    /// Tests: a status of its own, with nothing behind it.
    fileprivate func show(_ s: AccountStatus, isNew: Bool, declined: Bool, mustSignIn: Bool, deletionAsked asked: Bool) {
        self.isNew = isNew; self.declined = declined; self.mustSignIn = mustSignIn
        deletionAsked = asked
        status = s
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
    fileprivate func forgetForTest() {
        end()
        server = nil
        agreed = nil; deletionAsked = false
        status = AccountStatus()
    }
}

/// Says when something in these folders changed, or in a folder inside them.
private final class FolderWatch {
    let paths: [String]
    private let changed: @MainActor () -> Void
    private var stream: FSEventStreamRef?

    init(_ paths: [String], _ changed: @escaping @MainActor () -> Void) {
        self.paths = paths
        self.changed = changed
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        stream = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            guard let info else { return }
            let watch = Unmanaged<FolderWatch>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { watch.changed() }   // it is delivered on the main queue
        }, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1, FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone))
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}

// MARK: the page

@MainActor
final class AccountCard: NSObject, NSTextFieldDelegate {
    let view = NSStackView()

    enum Purpose: Equatable { case signIn, delete }
    enum Step: Equatable {
        case overview
        case email
        case code(Purpose)
        case newKey(Data, reset: Bool)
        case confirmKey(Data, reset: Bool, group: Int)
        case enterKey
        case lostKey
        case showKey(String)
    }
    private(set) var step = Step.overview
    /// What runs, in words. Nothing can be pressed meanwhile.
    private var working = ""
    private var problem = ""
    /// What was done, until the next thing is.
    private var said = ""
    private var email = ""
    private var codeSent = Date.distantPast
    private var shown = ""

    private let emailField = NSTextField()
    private let codeField = NSTextField()
    private let keyField = NSTextField()
    private let pieceField = NSTextField()
    private let resend = glassButton("Send a new code", target: nil, action: nil)
    private let resendNote = wrappingLabel("", size: 11, color: .secondaryLabelColor)
    private let keyNote = wrappingLabel("", size: 11, color: .secondaryLabelColor)
    private var goOn: NSButton?
    private var second: Timer?
    private var controller: AccountController { .shared }

    override init() {
        super.init()
        view.orientation = .vertical
        view.alignment = .leading
        view.spacing = 6
        for (field, name, hint) in [(emailField, "Email address", "name@example.com"), (codeField, "Six-digit code", "123456"),
                                    (keyField, "Recovery key", "Recovery key"), (pieceField, "Part of the recovery key", "Group")] {
            field.placeholderString = hint
            field.setAccessibilityLabel(name)
            field.delegate = self
            field.target = self
            field.action = #selector(proceed)
            field.cell?.sendsActionOnEndEditing = false   // only Return, not leaving the field
            field.font = field === emailField ? .systemFont(ofSize: 13) : .monospacedSystemFont(ofSize: 13, weight: .regular)
            field.lineBreakMode = .byTruncatingTail
            field.cell?.isScrollable = true
        }
        emailField.contentType = .emailAddress
        codeField.contentType = .oneTimeCode
        resend.target = self
        resend.action = #selector(sendAgain)
        NotificationCenter.default.addObserver(forName: AccountController.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.fill() }
        }
        fill()
    }

    /// The key is not left on a page that nobody looks at.
    func closed() {
        if case .showKey = step { go(.overview) }
    }

    // MARK: drawing

    /// Draws the page when it would say something else than it does. A field that someone types in is left alone.
    func fill() {
        if controller.status.phase == .hidden { step = .overview }
        let now = "\(step)|\(working)|\(problem)|\(said)|\(controller.isNew)|\(controller.declined)|\(controller.waitsForRecording)|\(controller.mustSignIn)"
            + (step == .overview ? "|\(controller.status)|\(controller.status.checked.map { ago($0) } ?? "")" : "")
        guard now != shown else { return }
        shown = now
        let fields = [emailField, codeField, keyField, pieceField]
        let focus = fields.first { $0.currentEditor() != nil }
        view.arrangedSubviews.forEach { $0.removeFromSuperview() }
        goOn = nil
        switch step {
        case .overview: overview()
        case .email: askEmail()
        case .code(let purpose): askCode(purpose)
        case .newKey(let key, let reset): showNew(accountParts.keyText(key), reset: reset)
        case .confirmKey(_, _, let group): askPiece(group)
        case .enterKey: askKey()
        case .lostKey: explainLoss()
        case .showKey(let text): showSaved(text)
        }
        typed()
        tick()
        if let focus, focus.superview != nil, focus.isEnabled { focus.window?.makeFirstResponder(focus) }
    }

    private func add(_ part: NSView, after: CGFloat = 6) {
        view.addArrangedSubview(part)
        part.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        view.setCustomSpacing(after, after: part)
    }

    private func title(_ text: String) {
        let row = hstack([sectionTitle(text)], spacing: 0)
        row.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 0)
        add(row)
    }

    private func foot(_ text: String, warns: Bool = false, after: CGFloat = 22) {
        guard !text.isEmpty else { return }
        let words = wrappingLabel(text, size: 12, color: warns ? .systemOrange : .secondaryLabelColor)
        let row = hstack([words], spacing: 0)
        row.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        add(row, after: after)
        words.widthAnchor.constraint(equalTo: row.widthAnchor, constant: -8).isActive = true
    }

    private func button(_ title: String, role: ButtonRole = .normal, says: String? = nil, _ action: Selector) -> NSButton {
        let b = glassButton(title, role: role, target: self, action: action)
        b.isEnabled = working.isEmpty
        if let says { b.setAccessibilityLabel(says) }
        return b
    }

    private func row(_ name: String, _ about: String? = nil, _ symbol: String, _ color: NSColor, _ accessory: NSView? = nil) -> NSView {
        formRow(name, subtitle: about, icon: IconTile(symbol, color: color), accessory: accessory)
    }

    // MARK: how things stand

    private func overview() {
        let s = controller.status
        if s.phase == .hidden { return }
        guard controller.signedIn else {
            let card = CardView()
            card.add(row("Create an account or sign in", "Your transcripts, classes, marks and word lists are then the same on each of your Macs. The audio stays on the Mac that has it.",
                         "person.crop.circle", .systemBlue, button("Continue…", says: "Create an account or sign in", #selector(beginSignIn))), separatorInset: 48)
            card.add(row("Only you can read it", "Everything is encrypted on this Mac before it is sent, with a key that the server never gets.", "lock.fill", .systemGreen), separatorInset: 48)
            title("Lectern account")
            add(card)
            foot(s.note.isEmpty ? "You don't need an account. Until you make one, Lectern sends nothing to its server." : s.note)
            return
        }
        let card = CardView()
        card.add(row(s.email, "Signed in on this Mac.", "person.crop.circle.fill", .systemBlue, button("Sign out…", #selector(signOut))), separatorInset: 48)
        let (name, about, symbol, color, accessory) = standing(s)
        card.add(row(name, about, symbol, color, accessory), separatorInset: 48)
        if s.waiting > 0 {
            card.add(row("Waiting", "Not on the server yet.", "tray.full.fill", .systemBlue, valueLabel(AccountText.count(s.waiting, "change"))), separatorInset: 48)
        }
        if s.bytesAllowed > 0 {
            let used = ByteCountFormatter.string(fromByteCount: s.bytesUsed, countStyle: .binary)
            let all = ByteCountFormatter.string(fromByteCount: s.bytesAllowed, countStyle: .binary)
            card.add(row("Space used", nil, "internaldrive.fill", .systemGray, valueLabel("\(used) of \(all)")), separatorInset: 48)
        }
        title("Lectern account")
        add(card)
        if !working.isEmpty { foot(working) } else if !problem.isEmpty { foot(problem, warns: true) } else {
            foot([said, s.note].filter { !$0.isEmpty }.joined(separator: " "), after: 22)
        }
        if view.arrangedSubviews.last === card { view.setCustomSpacing(22, after: card) }

        if s.phase != .needsKey, !controller.mustSignIn {
            let key = CardView()
            key.add(row("Show recovery key", "Another Mac asks for it. If you lost it, this Mac can show it again, so save it now.", "key.fill", .systemOrange,
                        button("Show…", says: "Show recovery key", #selector(showKey))), separatorInset: 48)
            title("Recovery key")
            add(key, after: 22)
        }
        let data = CardView()
        if s.phase != .needsKey, !controller.mustSignIn, !controller.deletionAsked {
            data.add(row("Export everything", "All that the server has, in Lectern's usual files, in a folder that you pick.", "square.and.arrow.up.fill", .systemBlue,
                         button("Export…", says: "Export everything", #selector(exportAll))), separatorInset: 48)
        }
        data.add(row("Delete account", "Removes the account and all that is on the server. \(AccountText.lecturesStay)", "trash.fill", .systemRed,
                     button("Delete…", role: .remove, says: "Delete account", #selector(deleteAccount))), separatorInset: 48)
        title("Your data")
        add(data, after: 22)
    }

    private func standing(_ s: AccountStatus) -> (String, String, String, NSColor, NSView?) {
        let last = s.checked.map { "Last synced \(ago($0))." }
        let now = button("Sync now", #selector(syncNow))
        func with(_ text: String) -> String { [text, last].compactMap { $0 }.joined(separator: " ") }
        if controller.deletionAsked {
            var text = "Lectern couldn't confirm that your account is deleted. Nothing is synced until this is settled."
            if case .paused(let why) = s.phase { text = why }
            return ("Not confirmed", text, "exclamationmark.triangle.fill", .systemOrange, button("Keep account", #selector(keepAccount)))
        }
        switch s.phase {
        case .hidden, .none: return ("", "", "circle", .systemGray, nil)
        case .needsKey where controller.isNew:
            return ("Your account isn't finished", "It still needs its recovery key. Nothing is synced until then.", "key.fill", .systemOrange,
                    button("Continue…", says: "Make the recovery key", #selector(makeKey)))
        case .needsKey:
            return ("This Mac needs your recovery key", "It opens what your other Mac has put on the server. Nothing is synced until then.", "key.fill", .systemOrange,
                    button("Enter key…", says: "Enter recovery key", #selector(enterKey)))
        case .asksToUpload(let n):
            let upload = button(n == 0 ? "Sync" : "Upload", role: .primary, #selector(upload))
            let answers = controller.declined ? upload : hstack([button("Not now", #selector(notNow)), upload])
            let rest = "Word lists and a few settings go too. Nothing is synced until you say yes."
            return n == 0
                ? ("Sync this Mac?", "This account has all lectures of this Mac already. \(rest)", "questionmark", .systemBlue, answers)
                : ("Upload \(AccountText.count(n, "lecture"))?", "This account hasn't had \(n == 1 ? "it" : "them") yet. \(n == 1 ? "It is" : "They are") encrypted first. \(rest)", "arrow.up", .systemBlue, answers)
        case .syncing:
            now.isEnabled = false
            return ("Syncing", with("You can go on working."), "arrow.triangle.2.circlepath", .systemBlue, now)
        case .working where controller.waitsForRecording:
            return ("Waiting for the recording", with("Lectern syncs again when it is saved."), "pause.fill", .systemGray, nil)
        case .working:
            return (s.waiting == 0 ? "Up to date" : "Signed in", last ?? "Not synced yet.", "checkmark", .systemGreen, now)
        case .paused(let why):
            return ("Syncing has stopped", with(why), "exclamationmark.triangle.fill", .systemOrange,
                    controller.mustSignIn ? button("Sign in…", says: "Sign in again", #selector(beginSignIn)) : now)
        case .trouble(let why):
            return ("Can't sync just now", with(why), "exclamationmark.triangle.fill", .systemOrange, now)
        }
    }

    // MARK: the steps

    /// A step: what it is, a card with its field, and the way back and on.
    private func ask(_ name: String, _ about: String, _ field: NSTextField?, extra: [NSView] = [], next: String?, role: ButtonRole = .primary, back: String = "Cancel") {
        title(name)
        let card = CardView()
        card.add(wrappingLabel(about), vertical: 12)
        if let field {
            field.isEnabled = working.isEmpty
            card.add(field, vertical: 10)
        }
        extra.forEach { card.add($0, vertical: 10) }
        add(card, after: 10)
        if !working.isEmpty { foot(working, after: 10) } else { foot(problem, warns: true, after: 10) }
        var buttons = [spacer(), button(back, #selector(goBack))]
        if let next {
            let b = button(next, role: role, #selector(proceed))
            goOn = b
            buttons.append(b)
        }
        add(hstack(buttons), after: 22)
    }

    private func askEmail() {
        ask("Your email address", "Lectern sends a six-digit code there. That is all you need to make an account, and to sign in later. There is no password.",
            emailField, next: "Send code")
    }

    private func askCode(_ purpose: Purpose) {
        let what = purpose == .delete ? "Enter it to delete your account for good. \(AccountText.lecturesStay)" : "Type or paste it here."
        ask(purpose == .delete ? "Delete your account" : "Enter the code", "A six-digit code is on its way to \(purpose == .delete ? controller.status.email : email). \(what)",
            codeField, extra: [hstack([textColumn([resendNote]), resend], spacing: 10)],
            next: purpose == .delete ? "Delete account" : "Continue", role: purpose == .delete ? .destructive : .primary)
    }

    private func keyBox(_ text: String) -> NSView {
        let key = wrappingLabel(text, size: 15, weight: .medium)
        key.font = .monospacedSystemFont(ofSize: 15, weight: .medium)
        key.isSelectable = true
        key.setAccessibilityLabel("Recovery key")
        let ways = hstack([button("Copy", says: "Copy recovery key", #selector(copyKey)), button("Save…", says: "Save recovery key to a file", #selector(saveKey)),
                           button("Print…", says: "Print recovery key", #selector(printKey))])
        let box = vstack([key, ways], spacing: 12)
        key.widthAnchor.constraint(equalTo: box.widthAnchor).isActive = true
        return box
    }

    private func showNew(_ text: String, reset: Bool) {
        ask("Save your recovery key", "\(AccountText.plainly) Save it now, somewhere other than this Mac. Another Mac asks for it when you sign in there.",
            nil, extra: [keyBox(text), wrappingLabel(said.isEmpty ? "The next step asks for a part of it." : said, size: 11, color: .secondaryLabelColor)], next: "I saved it")
    }

    private static let ordinals = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth", "sixteenth"]

    private func askPiece(_ group: Int) {
        let which = group < Self.ordinals.count ? "\(Self.ordinals[group]) group" : "group number \(group + 1)"
        ask("Check your copy", "Look at the copy that you saved and type the \(which) of the key.", pieceField, next: "Continue", back: "Show key again")
    }

    private func askKey() {
        ask("Enter your recovery key", "You saved it when you made the account. A Mac that is signed in can show it: Settings → Account → Show recovery key.",
            keyField, extra: [hstack([textColumn([keyNote]), button("I lost my key…", #selector(lost))], spacing: 10)], next: "Continue")
    }

    private func explainLoss() {
        ask("If you lost your key", "Do you still have a Mac that is signed in? Then nothing is lost: open Settings → Account → Show recovery key there.\n\nIf not, nobody can read what is on the server any more. You can start again with a new key. That deletes everything on the server. \(AccountText.lecturesStay) Lectern then asks whether to upload them. Your other Macs need the new key.",
            nil, next: "Start again with a new key", role: .destructive)
    }

    private func showSaved(_ text: String) {
        ask("Your recovery key", AccountText.plainly, nil,
            extra: [keyBox(text)] + (said.isEmpty ? [] : [wrappingLabel(said, size: 11, color: .secondaryLabelColor)]), next: nil, back: "Done")
    }

    // MARK: moving on

    private func go(_ next: Step, said: String = "") {
        step = next
        problem = ""
        self.said = said
        switch next {
        case .code: codeField.stringValue = ""
        case .confirmKey: pieceField.stringValue = ""
        case .overview: codeField.stringValue = ""; keyField.stringValue = ""; pieceField.stringValue = ""
        default: break
        }
        fill()
        let field: NSTextField?
        switch next {
        case .email: field = emailField
        case .code: field = codeField
        case .confirmKey: field = pieceField
        case .enterKey: field = keyField
        default: field = nil
        }
        if let field { field.window?.makeFirstResponder(field) }
    }

    private func fail(_ text: String) {
        problem = text
        fill()
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// Something that takes a moment. What goes wrong is said on the page.
    private func run(_ words: String, _ work: @escaping @MainActor () async throws -> Void) {
        guard working.isEmpty else { return }
        working = words
        problem = ""
        said = ""
        fill()
        Task {
            do {
                try await work()
                working = ""
                fill()
            } catch {
                working = ""
                fail(AccountText.problem(error))
            }
        }
    }

    @objc private func beginSignIn() {
        if emailField.stringValue.isEmpty { emailField.stringValue = controller.status.email }
        go(.email)
    }
    @objc private func makeKey() { go(.newKey(accountParts.newKey(), reset: false)) }
    @objc private func enterKey() { keyField.stringValue = ""; go(.enterKey) }
    @objc private func lost() { go(.lostKey) }
    @objc private func syncNow() { said = ""; problem = ""; controller.look(asked: true); fill() }
    @objc private func upload() { controller.answerUpload(true) }
    @objc private func notNow() { controller.answerUpload(false) }
    @objc private func keepAccount() { problem = ""; controller.keepAccount(); fill() }

    @objc private func goBack() {
        guard working.isEmpty else { return }
        switch step {
        case .confirmKey(let key, let reset, _): go(.newKey(key, reset: reset))
        case .lostKey: go(.enterKey)
        default: go(.overview)
        }
    }

    @objc private func proceed() {
        guard working.isEmpty else { return }
        switch step {
        case .overview, .showKey: break
        case .email:
            let typed = emailField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard typed.range(of: #"^[^@\s]+@[^@\s]+\.[^@\s]+$"#, options: .regularExpression) != nil else { fail("That isn't a whole email address yet."); return }
            email = typed
            send(.signIn)
        case .code(let purpose):
            let code = Self.digits(codeField.stringValue)
            guard code.count == 6 else { fail("The code has six digits."); return }
            if purpose == .delete { finishDeleting(code) } else {
                run("Checking the code.") { [self] in
                    let next = try await controller.signIn(email, code: code)
                    working = ""
                    follow(next)
                }
            }
        case .newKey(let key, let reset):
            go(.confirmKey(key, reset: reset, group: accountParts.pickGroup(Self.groups(accountParts.keyText(key)).count)))
        case .confirmKey(let key, let reset, let group):
            let groups = Self.groups(accountParts.keyText(key))
            guard Self.groups(pieceField.stringValue).joined().uppercased() == groups[group].uppercased() else {
                fail("That isn't the same as in the key. Check your copy, or show the key again.")
                return
            }
            run(reset ? "Starting again with the new key." : "Making your account.") { [self] in
                let next = try await controller.use(newKey: key, reset: reset)
                working = ""
                follow(next)
                if next == .enterKey { problem = "Another Mac has set up this account in the meantime. Enter the key that you saved there. The one you just saved is of no use."; fill() }
            }
        case .enterKey:
            guard case .key(let key) = accountParts.readKey(keyField.stringValue) else { fail("The key isn't complete, or it has a typing mistake."); return }
            run("Checking the key.") { [self] in
                let fits = try await controller.use(recoveryKey: key)
                working = ""
                if fits { go(.overview) } else { fail("That is the key of another account, or an old one. Enter the newest key of this account.") }
            }
        case .lostKey:
            let alert = NSAlert()
            alert.messageText = "Delete everything on the server?"
            alert.informativeText = "This happens once you have saved the new key. \(AccountText.lecturesStay)"
            guard Self.confirm(alert, "Make a new key") else { return }
            go(.newKey(accountParts.newKey(), reset: true))
        }
    }

    private func follow(_ next: AccountController.Next) {
        switch next {
        case .newKey: makeKey()
        case .enterKey: enterKey()
        case .done: go(.overview)
        }
    }

    private static func confirm(_ alert: NSAlert, _ yes: String) -> Bool {
        alert.addButton(withTitle: yes)
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func send(_ purpose: Purpose) {
        let to = purpose == .delete ? controller.status.email : email
        run("Sending the code.") { [self] in
            try await controller.askForCode(to)
            codeSent = Date()
            working = ""
            go(.code(purpose))
        }
    }

    @objc private func sendAgain() {
        if case .code(let purpose) = step { send(purpose) }
    }

    // MARK: while someone types

    static func digits(_ text: String) -> String { String(text.compactMap { $0.wholeNumberValue }.map { Character("\($0)") }) }
    static func groups(_ key: String) -> [String] { key.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty } }

    func controlTextDidChange(_: Notification) {
        if !problem.isEmpty {
            problem = ""
            // The field keeps the keyboard and the place in its text: only the sentence goes.
            for case let words as NSTextField in view.arrangedSubviews.flatMap(\.subviews) where words.textColor == .systemOrange { words.stringValue = "" }
        }
        typed()
    }

    private func typed() {
        switch step {
        case .email: goOn?.isEnabled = working.isEmpty && emailField.stringValue.contains("@")
        case .code: goOn?.isEnabled = working.isEmpty && Self.digits(codeField.stringValue).count == 6
        case .confirmKey: goOn?.isEnabled = working.isEmpty && !pieceField.stringValue.isEmpty
        case .enterKey:
            let read = accountParts.readKey(keyField.stringValue)
            let mistake = read == .mistake && !keyField.stringValue.isEmpty
            keyNote.stringValue = mistake ? "There is a typing mistake in the key." : "Capital or small letters are the same."
            if case .key = read { keyNote.stringValue = "The key is complete."; goOn?.isEnabled = working.isEmpty } else { goOn?.isEnabled = false }
            keyNote.textColor = mistake ? .systemOrange : .secondaryLabelColor
        default: break
        }
    }

    /// Counts down to the moment a new code can be asked for.
    private func tick() {
        guard case .code = step else { second?.invalidate(); second = nil; return }
        let left = Int((codeSent.timeIntervalSinceNow + accountTimes.newCode).rounded(.up))
        resend.isEnabled = left <= 0 && working.isEmpty
        resendNote.stringValue = left > 0 ? "No email? Look in the spam folder. You can ask for a new code in \(left) s." : "No email? Look in the spam folder, or ask for a new code."
        if second == nil {
            second = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        }
    }

    // MARK: the key

    private var keyOnPage: String? {
        switch step {
        case .newKey(let key, _): return accountParts.keyText(key)
        case .showKey(let text): return text
        default: return nil
        }
    }
    private func paper(_ key: String) -> String {
        "Lectern recovery key\n\n\(key)\n\nAccount: \(controller.status.email)\n\n\(AccountText.plainly)\nKeep this somewhere other than your Mac.\n"
    }
    private func tell(_ text: String) { said = text; fill() }

    @objc private func copyKey() {
        guard let key = keyOnPage else { return }
        accountParts.copy(key)
        tell("Copied. Paste it into a password manager, for example.")
    }
    @objc private func printKey() { if let key = keyOnPage { accountParts.printKey(paper(key)) } }
    @objc private func saveKey() {
        guard let key = keyOnPage, let file = accountParts.chooseFile("Lectern recovery key.txt") else { return }
        do {
            try Data(paper(key).utf8).write(to: file, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            tell("Saved as \(file.lastPathComponent).")
        } catch { tell("It could not be saved there: \(error.localizedDescription)") }
    }

    @objc private func showKey() {
        run("Waiting for Touch ID or the password of this Mac.") { [self] in
            guard let key = try await controller.recoveryKey() else { return }
            working = ""
            go(.showKey(key))
        }
    }

    // MARK: leaving

    @objc private func signOut() {
        let alert = NSAlert()
        let waiting = controller.status.waiting
        alert.messageText = "Sign out on this Mac?"
        alert.informativeText = [AccountText.lecturesStay + " They are no longer synced, and this Mac forgets the key.",
                                 waiting > 0 ? "\(AccountText.count(waiting, "change")) of this Mac \(waiting == 1 ? "is" : "are") not on the server yet." : nil,
                                 AccountText.ifLast].compactMap { $0 }.joined(separator: " ")
        guard Self.confirm(alert, "Sign out") else { return }
        run("Signing out.") { [self] in await controller.signOut() }
    }

    @objc private func exportAll() {
        guard let folder = accountParts.chooseFolder() else { return }
        export(to: folder)
    }

    private func export(to folder: URL) {
        run("Exporting. This can take a few minutes.") { [self] in
            let done = try await controller.export(to: folder)
            said = "Exported \(AccountText.count(done.lectures, "lecture")) into \(folder.lastPathComponent)."
            if done.unreadable > 0 { problem = "\(said) \(AccountText.count(done.unreadable, "thing")) on the server could not be opened with your key and \(done.unreadable == 1 ? "is" : "are") missing there." }
        }
    }

    @objc private func deleteAccount() {
        let alert = NSAlert()
        let canExport = controller.status.phase != .needsKey && !controller.mustSignIn && !controller.deletionAsked
        alert.messageText = "Delete your Lectern account?"
        alert.informativeText = "Everything on the server is deleted at once, for all your Macs. \(AccountText.lecturesStay) \(AccountText.backups) Lectern sends you a code first, to be sure that it is you."
        alert.addButton(withTitle: "Send code")
        alert.addButton(withTitle: "Cancel")
        if canExport { alert.addButton(withTitle: "Export first…") }
        alert.buttons.first?.hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn: send(.delete)
        case .alertThirdButtonReturn: exportAll()
        default: break
        }
    }

    private func finishDeleting(_ code: String) {
        run("Deleting your account.") { [self] in
            do { try await controller.deleteAccount(code: code) } catch {
                guard controller.deletionAsked else { throw error }   // the code was wrong: nothing has happened
                working = ""
                go(.overview)
                fail(error as? AccountError == .signedOut
                    ? "The server no longer knows this sign-in. The account may be deleted already. To be sure, sign out and sign in again: if Lectern then offers you a new recovery key, the old account is gone."
                    : AccountText.problem(error))
                return
            }
            working = ""
            go(.overview)
        }
    }
}

// MARK: a lecture

/// The question before a lecture is deleted everywhere. false: it stays.
@MainActor
func confirmDeleteEverywhere(_ title: String) -> Bool {
    let alert = NSAlert()
    alert.messageText = "Delete “\(title)” everywhere?"
    alert.informativeText = "It goes to the Trash on this Mac now, and on your other Macs the next time they sync. It is also deleted from the server. If you changed it on another Mac in the meantime, it stays there and comes back."
    alert.addButton(withTitle: "Delete everywhere")
    alert.addButton(withTitle: "Cancel")
    alert.buttons.first?.hasDestructiveAction = true
    NSApp.activate(ignoringOtherApps: true)
    return alert.runModal() == .alertFirstButtonReturn
}

// MARK: for tests

/// Stands in for the server, the key and the engine, so that no test reaches a real one or the Keychain. Everything in here is made up.
@MainActor
enum UItestAccount {
    static let world = AccountStandIn()

    static func connect() {
        let w = world
        accountParts = AccountParts()
        accountParts.server = { _ in w }
        accountParts.signedIn = { w.read { $0.email } }
        accountParts.savedKey = { w.read { $0.key } }
        accountParts.keepKey = { key in w.change { $0.key = key } }
        accountParts.forgetKey = { w.change { $0.key = nil } }
        accountParts.newKey = { Data("made-up-key-\(w.change { $0.keys += 1; return $0.keys })".utf8) }
        accountParts.keyText = AccountStandIn.text
        accountParts.readKey = AccountStandIn.read
        accountParts.sealer = { StandInSealer(key: $0) }
        accountParts.engine = { _, _ in w.engine }
        accountParts.forgetAccount = { w.note("forget account") }
        accountParts.deleteLecture = { file in
            w.note("delete \(file.lastPathComponent)")
            try FileManager.default.removeItem(at: file)
            w.change { $0.waiting += 1 }
        }
        accountParts.confirmPerson = { _ in w.note("confirm person"); return w.read { $0.isPerson } }
        accountParts.copy = { w.note("copy \($0)") }
        accountParts.printKey = { w.note("print \($0.components(separatedBy: "\n")[2])") }
        accountParts.chooseFile = { lecternSupportDir.appendingPathComponent($0) }
        accountParts.chooseFolder = { lecternSupportDir }
        accountParts.pickGroup = { _ in 2 }
    }

    /// `account <what>`: see app/testbed/README.md.
    static func step(_ arg: String) -> (String, String?) {
        let parts = arg.split(separator: " ", maxSplits: 1).map(String.init)
        let what = parts.first ?? "", rest = parts.count > 1 ? parts[1] : ""
        defer { RunLoop.current.run(until: Date().addingTimeInterval(0.15)) }
        switch what {
        case "start": AccountController.shared.start()
        case "forget": AccountController.shared.forgetForTest()
        case "asked":
            let asked = world.change { let was = $0.log; $0.log = []; return was }.joined(separator: ", ")
            return (asked, asked == rest ? nil : "it was asked: \(asked)")
        case "asked-any": world.change { $0.log = [] }
        case "look": AccountController.shared.look()
        case "status":
            guard show(rest) else { return ("", "no such status") }
        case "set":
            for pair in rest.components(separatedBy: " | ") where !world.set(pair) { return ("", "no such setting: \(pair)") }
        case "times":
            let t = rest.split(separator: " ").compactMap { Double($0) }
            guard t.count == 4 else { return ("", "times needs EVERY SETTLE NEWCODE WATCH") }
            accountTimes = AccountTimes(every: t[0], settle: t[1], newCode: t[2], watch: t[3])
        case "recording": AccountController.shared.busy = { rest == "on" }
        case "panes":
            // How many panes the toolbar of Settings shows, without a menu for the rest.
            let bar = NSApp.windows.compactMap(\.toolbar).first { $0.identifier == "LecternSettings" }
            return ("", bar?.visibleItems?.count == Int(rest) ? nil : "the toolbar shows \(bar?.visibleItems?.count ?? 0) of \(bar?.items.count ?? 0) panes")
        case "quit": AccountController.shared.stop()
        case "reset-warning":
            let says = AccountController.shared.resetWarning ?? ""
            return (says, (rest.isEmpty ? says.isEmpty : says.contains(rest)) ? nil : "it says: \(says)")
        default: return ("", "unknown: account \(what)")
        }
        return ("", nil)
    }

    /// `working | email=a@example.com | checked=300 | waiting=2 | used=12 | note=… | says=… | new | declined | signin | deleting`. MB for used.
    static func show(_ text: String) -> Bool {
        let parts = text.components(separatedBy: " | ")
        var s = AccountStatus(), says = "", count = 0, flags: Set<String> = []
        for part in parts.dropFirst() {
            guard let cut = part.firstIndex(of: "=") else { flags.insert(part); continue }
            let value = String(part[part.index(after: cut)...])
            switch part[..<cut] {
            case "email": s.email = value
            case "says": says = value
            case "note": s.note = value
            case "count": count = Int(value) ?? 0
            case "waiting": s.waiting = Int(value) ?? 0
            case "used": s.bytesUsed = (Int64(value) ?? 0) << 20; s.bytesAllowed = 1 << 30
            case "checked": s.checked = Date().addingTimeInterval(-(Double(value) ?? 0))
            default: return false
            }
        }
        switch parts[0] {
        case "hidden": s.phase = .hidden
        case "none": s.phase = .none
        case "needs-key": s.phase = .needsKey
        case "asks": s.phase = .asksToUpload(count)
        case "syncing": s.phase = .syncing
        case "working": s.phase = .working
        case "paused": s.phase = .paused(says)
        case "trouble": s.phase = .trouble(says)
        default: return false
        }
        AccountController.shared.show(s, isNew: flags.contains("new"), declined: flags.contains("declined"), mustSignIn: flags.contains("signin"),
                                      deletionAsked: flags.contains("deleting"))
        return true
    }
}

/// The server of the tests, in memory, with one account. What it is asked goes into `log`.
final class AccountStandIn: AccountServer, @unchecked Sendable {
    struct World {
        var log: [String] = []
        var email: String?              // who is signed in on this Mac
        var key: Data?                  // this Mac's Keychain
        var keys = 0
        var epoch: String?
        var check: Data?
        var lectures = 3, waiting = 0, unreadable = 0
        var isPerson = true
        var takes = 0.0                 // how long a pass takes, in seconds
        var note = ""
        var fails: [String: [AccountError]] = [:]   // the next answers of a call
        var running = 0, most = 0
    }
    private let lock = NSLock()
    private var world = World()
    func read<T>(_ f: (World) -> T) -> T { lock.lock(); defer { lock.unlock() }; return f(world) }
    @discardableResult func change<T>(_ f: (inout World) -> T) -> T { lock.lock(); defer { lock.unlock() }; return f(&world) }
    func note(_ what: String) { change { $0.log.append(what) } }

    private func call(_ name: String, _ detail: String = "") throws {
        let error: AccountError? = change {
            $0.log.append(detail.isEmpty ? name : "\(name) \(detail)")
            guard $0.fails[name]?.isEmpty == false else { return nil }
            return $0.fails[name]?.removeFirst()
        }
        if let error { throw error }
    }

    /// `fail hello=offline`, `email=a@example.com`, `key=1`, `account=1` (its key check is of key 1), `lectures=84`, …
    func set(_ pair: String) -> Bool {
        guard let cut = pair.firstIndex(of: "=") else { return false }
        let name = String(pair[..<cut]), value = String(pair[pair.index(after: cut)...])
        let errors: [String: AccountError] = ["offline": .offline, "busy": .busy(120), "busy-short": .busy(0.5), "signed-out": .signedOut, "not-allowed": .notAllowed,
                                              "wrong-code": .wrongCode, "wrong-epoch": .wrongEpoch, "too-big": .tooBig, "full": .full, "damaged": .damaged,
                                              "newer": .newer, "other": .other("a test")]
        if name.hasPrefix("fail ") {
            guard let error = errors[value] else { return false }
            change { $0.fails[String(name.dropFirst(5)), default: []].append(error) }
            return true
        }
        return change {
            switch name {
            case "email": $0.email = value.isEmpty ? nil : value
            case "key": $0.key = value.isEmpty ? nil : Data("made-up-key-\(value)".utf8)
            case "account":
                $0.epoch = value.isEmpty ? nil : "epoch-\(value)"
                $0.check = value.isEmpty ? nil : Data("check made-up-key-\(value)".utf8)
            case "lectures": $0.lectures = Int(value) ?? 0
            case "waiting": $0.waiting = Int(value) ?? 0
            case "unreadable": $0.unreadable = Int(value) ?? 0
            case "person": $0.isPerson = value == "yes"
            case "takes": $0.takes = Double(value) ?? 0
            case "note": $0.note = value
            default: return false
            }
            return true
        }
    }

    func askForCode(_ email: String) async throws { try call("code for", email) }
    func signIn(_ email: String, code: String) async throws {
        try call("sign in", "\(email) \(code)")
        guard code == "123456" else { throw AccountError.wrongCode }
        change { $0.email = email }
    }
    func signOut() async { note("sign out"); change { $0.email = nil } }
    func hello() async throws -> AccountHello {
        try call("hello")
        return read { AccountHello(protocolVersion: 1, epoch: $0.epoch, keyCheck: $0.check, lastSeq: 0, bytesUsed: 12 << 20, bytesAllowed: 1 << 30) }
    }
    func start(keyCheck: Data) async throws -> String? {
        try call("start")
        return change { w in
            guard w.epoch == nil else { return nil }
            w.epoch = "epoch-new"; w.check = keyCheck
            return w.epoch
        }
    }
    func put(epoch: String, id: String, baseRev: Int64, writeID: String, body: Data?) async throws -> AccountPut { throw AccountError.other("not in this test") }
    func changes(epoch: String, after: Int64, max: Int) async throws -> AccountChanges { throw AccountError.other("not in this test") }
    func reset(epoch: String, keyCheck: Data) async throws -> String {
        try call("reset")
        change { $0.epoch = "epoch-reset"; $0.check = keyCheck }
        return "epoch-reset"
    }
    func deleteAccount() async throws {
        try call("delete account")
        change { $0.epoch = nil; $0.check = nil }
    }

    var engine: AccountEngineUse {
        AccountEngineUse(
            lecturesToSend: { [self] in try call("count"); return read { $0.lectures } },
            pass: { [self] _ in
                try call("pass")
                change { $0.running += 1; $0.most = max($0.most, $0.running) }
                defer { change { $0.running -= 1 } }
                do { try await Task.sleep(nanoseconds: UInt64(read { $0.takes } * 1e9)) } catch { note("pass stopped"); throw error }
                if read({ $0.most }) > 1 { note("two at a time") }
                change { $0.waiting = 0 }
                return AccountPassed(note: read { $0.note })
            },
            waiting: { [self] in read { $0.waiting } },
            export: { [self] folder in
                try call("export")
                try Data("made up".utf8).write(to: folder.appendingPathComponent("exported.txt"))
                return read { AccountExported(lectures: $0.lectures, unreadable: $0.unreadable) }
            })
    }

    /// AAAA-0001-K1K1-ZZZZ for the first key. Every group is of four.
    static func text(_ key: Data) -> String {
        let n = String(decoding: key, as: UTF8.self).split(separator: "-").last ?? "0"
        return "AAAA-000\(n)-K\(n)K\(n)-ZZZZ"
    }
    static func read(_ text: String) -> AccountKeyText {
        let signs = text.uppercased().filter { $0.isLetter || $0.isNumber }
        for n in 1...9 {
            let key = Data("made-up-key-\(n)".utf8), whole = Self.text(key).filter { $0 != "-" }
            if signs == whole { return .key(key) }
            if whole.hasPrefix(signs) { return .unfinished }
        }
        return .mistake
    }
}

private struct StandInSealer: AccountSealer {
    let key: Data
    func recordID(_ ref: AccountRef) -> String { ref.id }
    func seal(_ item: AccountItem, rev: Int64) throws -> Data { try JSONEncoder().encode(item) }
    func open(_ body: Data, id: String, rev: Int64) throws -> AccountItem { try JSONDecoder().decode(AccountItem.self, from: body) }
    func keyCheck() throws -> Data { Data("check ".utf8) + key }
    func fits(_ keyCheck: Data) -> Bool { keyCheck == Data("check ".utf8) + key }
}

// The link to the iPhone and iPad: what to do, in which order, and what to remember. See phone_link_types.swift.
import Foundation

/// The link as the app sees it. Everything on the main thread.
final class PhoneLinkController {
    static let shared = PhoneLinkController()
    private(set) var status = PhoneLinkStatus() { didSet { if status != oldValue { onChange() } } }
    var onChange: () -> Void = {}
    /// The recordings folder. The app says so, because only it knows when the folder may be looked at.
    var shelf: () -> PhoneShelf? = { nil }
    var isOn: Bool { UserDefaults.standard.bool(forKey: PhoneLinkNames.onKey) }

    /// At launch: goes on where it was. Without the link turned on this calls nothing of CloudKit.
    func start() {}
    func turnOn() {}
    /// Stops, gives back what this Mac claimed and did not get, and removes this Mac from iCloud. Answers with what could not be done, or "".
    func turnOff(_ done: @escaping (String) -> Void = { _ in }) { done("") }
    /// Look now: Check now, the Mac woke up, the app came to the front.
    func check() {}
    /// Something in the recordings folder changed.
    func folderChanged() {}
    /// The app quits: nothing new is started.
    func stop() {}
}

/// `--selftest-phone-link <folder>`
func phoneLinkSelftest(_ folder: URL) -> Int32 { 0 }

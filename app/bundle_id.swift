// The app's ID, and what an install from before 0.0.22 kept under the old one. Until then it was com.<user>.meeting-recorder, from
// when the app was called MeetingRecorder. macOS keeps an app's settings and permissions by its ID. The settings are copied here,
// the permissions can't be. Recordings, the setup and the background jobs don't depend on it.
import Foundation

/// The same as in Info.plist. A copy made for a test has another one.
let lecternBundleID = "com.julian.lectern"
/// The published versions, and those that someone built on their own Mac.
let oldLecternBundleIDs = ["com.julian.meeting-recorder"]
    + (NSUserName() == "julian" ? [] : ["com.\(NSUserName()).meeting-recorder"])
/// In the settings once the old ones were taken over, or are not wanted: a factory reset must not bring them back.
let settingsMovedKey = "settingsMovedFrom"

/// Before anything reads a setting. The old ones stay where they are, so going back to an older version finds them.
func moveSettingsFromOldID() {
    guard Bundle.main.bundleIdentifier == lecternBundleID, env["WORK_DIR"] == nil,
          !CommandLine.arguments.contains(where: { $0.hasPrefix("--selftest") || $0.hasPrefix("--uitest") }) else { return }
    copySettings(from: oldLecternBundleIDs, to: lecternBundleID)
}

/// Once. What the new domain has already wins.
func copySettings(from old: [String], to new: String) {
    let defaults = UserDefaults.standard
    let mine = defaults.persistentDomain(forName: new) ?? [:]
    guard mine[settingsMovedKey] == nil else { return }
    for id in old {
        guard let theirs = defaults.persistentDomain(forName: id), !theirs.isEmpty else { continue }
        var all = theirs.merging(mine) { _, kept in kept }
        all["SUFeedURL"] = mine["SUFeedURL"]   // only a test of a release sets one, and it must not stay
        all[settingsMovedKey] = id
        defaults.setPersistentDomain(all, forName: new)
        defaults.synchronize()
        return
    }
}

/// The login item is a file named after the ID. With the old one still there, Lectern would be started twice at login.
/// Only the file goes: unloading the job would end this Lectern if that job started it. launchd forgets it at the next login.
func removeOldLoginItems(in folder: URL, ids: [String] = oldLecternBundleIDs) {
    for id in ids {
        let plist = folder.appendingPathComponent("\(id).plist")
        guard let root = NSDictionary(contentsOf: plist) as? [String: Any],
              let program = (root["ProgramArguments"] as? [String])?.first,
              ["Lectern", "MeetingRecorder"].contains((program as NSString).lastPathComponent) else { continue }
        try? FileManager.default.removeItem(at: plist)
    }
}

/// `--selftest-bundle-id <folder>`: settings and login item under made-up IDs, next to this test copy's own.
func selftestBundleID(_ folder: URL) {
    let fm = FileManager.default, defaults = UserDefaults.standard
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    var problems: [String] = []
    func check(_ ok: Bool, _ message: String) { if !ok { problems.append(message) } }

    let base = Bundle.main.bundleIdentifier ?? "com.lectern.selftest"
    let none = base + ".none", old = base + ".old", new = base + ".new"
    defer { for id in [none, old, new] { defaults.removePersistentDomain(forName: id) } }
    func settings(_ id: String) -> [String: Any] { defaults.persistentDomain(forName: id) ?? [:] }

    copySettings(from: [none, old], to: new)
    check(settings(new).isEmpty, "something was copied from nowhere")
    defaults.setPersistentDomain(["reminderOn": false, "appIconColour": "teal", "classColours": ["Calculus": 3],
                                  "SUFeedURL": "https://example.com/appcast.xml"], forName: old)
    defaults.setPersistentDomain(["appIconColour": "amber"], forName: new)
    copySettings(from: [none, old], to: new)
    check(settings(new)["reminderOn"] as? Bool == false, "a setting was not copied")
    check(settings(new)["classColours"] as? [String: Int] == ["Calculus": 3], "the class colours were not copied")
    check(settings(new)["appIconColour"] as? String == "amber", "a newer setting was replaced")
    check(settings(new)["SUFeedURL"] == nil, "the feed of a release test was copied")
    check(settings(old).count == 4, "the old settings changed")
    defaults.setPersistentDomain(["reminderOn": true], forName: old)
    copySettings(from: [none, old], to: new)
    check(settings(new)["reminderOn"] as? Bool == false, "it was copied a second time")

    func login(_ name: String, _ program: String) -> URL {
        let plist = folder.appendingPathComponent("\(name).plist")
        _ = (["Label": name, "ProgramArguments": [program], "RunAtLoad": true] as NSDictionary).write(to: plist, atomically: true)
        return plist
    }
    let ours = login("old-lectern", "/Applications/Lectern.app/Contents/MacOS/Lectern")
    let other = login("old-other", "/usr/bin/true"), kept = login("new-lectern", "/Applications/Lectern.app/Contents/MacOS/Lectern")
    removeOldLoginItems(in: folder, ids: ["old-lectern", "old-other", "not-there"])
    check(!fm.fileExists(atPath: ours.path), "the old login item is still there")
    check(fm.fileExists(atPath: other.path), "another program's login item was removed")
    check(fm.fileExists(atPath: kept.path), "the new login item was removed")

    check(oldLecternBundleIDs.contains("com.julian.meeting-recorder"), "the published versions' ID is not looked for")
    check(!oldLecternBundleIDs.contains(lecternBundleID), "the new ID counts as an old one")
    try? ((problems.isEmpty ? "OK" : problems.joined(separator: "; ")) + "\n")
        .write(to: folder.appendingPathComponent("status.txt"), atomically: true, encoding: .utf8)
}

// Settings → Factory reset… puts Lectern's choices back to the defaults it shipped with.
// Recordings, transcripts, word lists, downloaded models, the private runtime, and the
// recordings folder stay. Who spoke when in each draft's sound goes: the accurate pass asks again. Canvas, cloud keys, and Lectern's own Google Calendar sign-in go.
// The link to the iPhone and iPad is turned off before this, by the app: iCloud has to answer.
import Cocoa

/// The registered defaults Settings reads when a key has never been saved.
func registerLecternDefaults() {
    UserDefaults.standard.register(defaults: ["reminderOn": true, "reminderMinutes": 10, "micInputUID": ""])
    UserDefaults.standard.register(defaults: MenuBarPref.defaults)
    UserDefaults.standard.register(defaults: AudioPref.defaults)
    UserDefaults.standard.register(defaults: KeyClickPref.defaults)
    UserDefaults.standard.register(defaults: HotkeyPref.defaults)
}

/// What the dialog says before anything is reset.
func factoryResetQuestion(phoneLinkOn: Bool) -> String {
    ["Settings, models, naming, the menu bar, integrations, and Advanced settings go back to their defaults. Canvas, cloud keys, and Lectern's Google Calendar sign-in are forgotten.",
     phoneLinkOn ? "The link to your iPhone and iPad is turned off, and this Mac is removed from your iCloud." : nil,
     "Recordings, transcripts, word lists, downloaded models, and the recordings folder stay."].compactMap { $0 }.joined(separator: " ")
}

/// How long a factory reset waits for iCloud, in seconds. A test makes it shorter.
var phoneLinkPatience = 30.0

/// Turns the link off and answers once, with what could not be done or "". Without the network iCloud may never answer, and a reset
/// can't wait for that.
func turnPhoneLinkOff(_ done: @escaping (String) -> Void) {
    var answered = false
    func answer(_ problem: String) {
        guard !answered else { return }
        answered = true
        done(problem)
    }
    phoneLinkUse.turnOff(answer)
    DispatchQueue.main.asyncAfter(deadline: .now() + phoneLinkPatience) {
        answer("iCloud did not answer, so this Mac can still be listed in your iCloud. The link is off all the same.")
    }
}

/// Drop every saved preference, then put the registered defaults back.
func resetLecternPreferences() {
    if let domain = Bundle.main.bundleIdentifier, !domain.isEmpty {
        UserDefaults.standard.removePersistentDomain(forName: domain)
        // Or the next start would take over the settings of the old ID.
        if domain == lecternBundleID { UserDefaults.standard.set("reset", forKey: settingsMovedKey) }
    }
    ClassColours.reset()
    ClassIcons.reset()
    registerLecternDefaults()
    UserDefaults.standard.synchronize()
}

/// The setup a factory reset writes: pipeline defaults, Claude off, the current recordings folder.
func factoryResetSetup() -> Setup {
    var s = Setup()
    s.completed = true
    s.claudeSort = false
    s.claudeNotes = false
    s.schedule = "calendar"
    s.when = "soon"
    s.overnight = "leave"
    s.host = ""
    s.advanced = [:]
    let current = meetingsDir.standardizedFileURL.path
    if isInICloudDrive(meetingsDir) { s.save = "icloud" }
    else if current == localMeetingsDirectory().standardizedFileURL.path { s.save = "local" }
    else { s.save = "folder" }
    s.meetingsDir = current
    if let catalog = loadModelCatalog() {
        // The home machine is being cleared, so the pick is for this Mac: the saved agents still name the old one.
        let rec = recommendedPair(catalog, host: "")
        s.fastModel = rec.fast
        s.accurateModel = rec.accurate
        s.modelLevel = rec.level
    }
    return onThisKindOfMac(s)
}

/// Advanced knobs live on the agents until they are removed. A default setup leaves those keys as they were.
func resetLecternAgentsToDefaults() {
    let pipelineKeys = advancedKnobs.filter { !$0.watchdog }.map(\.key)
    let watchdogKeys = advancedKnobs.filter(\.watchdog).map(\.key)
    _ = patchLaunchAgent("meeting-transcriber",
                         updates: ["CLASSIFIER": "rules", "NOTES": "0", "ONLY_ON_AC": intelMac ? "1" : "0", "TRANSCRIBE_WHEN": intelMac ? "overnight" : "soon"],
                         removing: pipelineKeys, inbox: nil)
    _ = patchLaunchAgent("meeting-transcriber.nightly",
                         updates: ["CLASSIFIER": "rules", "NOTES": "0", "ACCURATE_HOST": "", "NIGHT_START": "1", "NIGHT_END": "7"],
                         removing: pipelineKeys, inbox: nil)
    _ = patchLaunchAgent("meeting-transcriber.watchdog", updates: [:], removing: watchdogKeys, inbox: nil)
}

/// Put Lectern's settings, integrations, and pipeline choices back to a new install.
@discardableResult
func factoryResetLectern() -> [String] {
    resetLecternPreferences()
    saveNamingScheme(NamingScheme(preset: "current", tokens: currentNamingTokens))
    try? FileManager.default.removeItem(at: cloudClientsURL())
    try? FileManager.default.removeItem(at: cloudKeysURL())
    clearCanvas()
    let work = lecternSupportDir
    try? FileManager.default.removeItem(at: lecternGoogleTokenURL(work))
    try? FileManager.default.removeItem(at: lecturePicksURL(work))
    try? FileManager.default.removeItem(at: work.appendingPathComponent("google-oauth.keys.json"))
    try? FileManager.default.removeItem(at: work.appendingPathComponent("schedule-upload.json"))
    clearScheduleOcrCache()
    try? FileManager.default.removeItem(at: cachesDir.appendingPathComponent("meeting-transcriber-speakers"))   // SPEAKERS_KEPT in transcribe_meetings.py
    try? FileManager.default.removeItem(at: work.appendingPathComponent("classes.json"))
    try? FileManager.default.removeItem(at: work.appendingPathComponent("past-classes.json"))
    try? FileManager.default.removeItem(at: work.appendingPathComponent("class-list.json"))
    if loadModelCatalog() == nil {
        try? FileManager.default.removeItem(at: modelChoiceURL())
    }
    let notes = applySetup(factoryResetSetup())
    resetLecternAgentsToDefaults()
    AppIcon.reload()
    return notes
}

/// `--selftest-factory-reset <folder>`: seed non-default choices, reset, and write what remains.
func runFactoryResetSelftest(_ out: URL) {
    let fm = FileManager.default
    try? fm.createDirectory(at: out, withIntermediateDirectories: true)
    func fail(_ msg: String) {
        try? "FAILED: \(msg)\n".write(to: out.appendingPathComponent("FAILED"), atomically: true, encoding: .utf8)
    }
    guard env["LAUNCH_AGENTS_DIR"] != nil, env["SETUP_FILE"] != nil, env["MODEL_CONFIG"] != nil else {
        fail("LAUNCH_AGENTS_DIR, SETUP_FILE and MODEL_CONFIG are required")
        return
    }

    let defaults = UserDefaults.standard
    let domain = Bundle.main.bundleIdentifier ?? ""
    let kept = defaults.persistentDomain(forName: domain) ?? [:]
    defer {
        defaults.setPersistentDomain(kept, forName: domain)
        RecordHotKeyCenter.shared.applyFromDefaults()
    }

    defaults.set(false, forKey: "reminderOn")
    defaults.set(5, forKey: "reminderMinutes")
    defaults.set("high", forKey: AudioPref.qualityKey)
    defaults.set("teal", forKey: AppIcon.paletteKey)
    defaults.set("dark", forKey: AppIcon.lookKey)
    defaults.set(false, forKey: MenuBarPref.showKey)
    defaults.set("waveform", forKey: MenuBarPref.iconKey)
    HotkeyPref.save(RecordHotKey(keyCode: 15, modifiers: [.control, .option, .command]))
    defaults.set(true, forKey: "scheduleCleared")
    defaults.set("com.apple.Safari", forKey: SystemAudioApps.lastKey)
    defaults.set(true, forKey: PhoneLinkNames.onKey)
    ClassColours.set("Calculus", 3)
    ClassIcons.set("Calculus", "function")

    var seeded = Setup()
    seeded.completed = true
    seeded.save = "folder"
    seeded.meetingsDir = meetingsDir.path
    seeded.when = "plugged"
    seeded.host = "me@gpu"
    seeded.claudeSort = true
    seeded.claudeNotes = true
    seeded.advanced = ["SETTLE_SECONDS": "30", "DRAFT_DAYS": "5"]
    writeSetup(seeded)
    writeModelChoice(fast: "v2", accurate: "off", level: nil)
    saveNamingScheme(NamingScheme(preset: "course-number", tokens: ["date", "course_code", "number"]))
    saveCloudStore(CloudStore(draft: "testhost01", accurate: nil, clients: [
        CloudClient(id: "testhost01", name: "Test", kind: "openai", baseURL: "http://127.0.0.1:9/v1",
                    model: "whisper-1", language: "en", check: "ok", checkDetail: nil),
    ]))
    saveCloudKeys(["testhost01": "secret"])
    saveCanvasAccount(CanvasAccount(url: "https://canvas.example", user: "Ada", courses: [], ignored: []))
    saveCanvasToken("canvas-secret")
    try? Data("{}".utf8).write(to: lecternGoogleTokenURL(lecternSupportDir))
    saveLecturePicks([LecturePick(eventId: "e1", calendarId: "c1", title: "Calc", className: "Calculus",
                                  kind: "lecture", source: "google")], workDir: lecternSupportDir)
    try? Data("{}".utf8).write(to: lecternSupportDir.appendingPathComponent("google-oauth.keys.json"))
    try? Data("{}".utf8).write(to: lecternSupportDir.appendingPathComponent("schedule-upload.json"))
    try? Data("[]".utf8).write(to: lecternSupportDir.appendingPathComponent("classes.json"))
    try? Data("[]".utf8).write(to: lecternSupportDir.appendingPathComponent("past-classes.json"))

    try? fm.createDirectory(at: launchAgentsDir, withIntermediateDirectories: true)
    for (suffix, envVars) in [
        ("meeting-transcriber", ["CLASSIFIER": "haiku", "NOTES": "1", "ONLY_ON_AC": "1", "TRANSCRIBE_WHEN": "plugged",
                                 "SETTLE_SECONDS": "30", "MEETINGS_DIR": meetingsDir.path]),
        ("meeting-transcriber.nightly", ["CLASSIFIER": "haiku", "NOTES": "1", "ACCURATE_HOST": "me@gpu",
                                         "NIGHT_START": "0", "NIGHT_END": "0", "SETTLE_SECONDS": "30",
                                         "MEETINGS_DIR": meetingsDir.path]),
        ("meeting-transcriber.watchdog", ["DRAFT_DAYS": "5", "STUCK_MINUTES": "30"]),
    ] as [(String, [String: String])] {
        let root: [String: Any] = ["Label": "com.\(NSUserName()).\(suffix)", "EnvironmentVariables": envVars]
        (root as NSDictionary).write(to: launchAgentsDir.appendingPathComponent("com.\(NSUserName()).\(suffix).plist"),
                                     atomically: true)
    }

    let transcript = transcripts.appendingPathComponent("kept.md")
    try? fm.createDirectory(at: transcripts, withIntermediateDirectories: true)
    try? "kept\n".write(to: transcript, atomically: true, encoding: .utf8)
    let vocab = vocabDir.appendingPathComponent("Calculus.txt")
    try? fm.createDirectory(at: vocabDir, withIntermediateDirectories: true)
    try? "@match: Calc\n".write(to: vocab, atomically: true, encoding: .utf8)

    _ = factoryResetLectern()

    var lines: [String] = []
    func flag(_ name: String, _ ok: Bool) { lines.append("\(name): \(ok ? "yes" : "no")") }
    let setup = loadSetup()
    flag("setup completed", setup?.completed == true)
    flag("setup when soon", setup?.when == (intelMac ? "overnight" : "soon"))
    flag("setup host empty", (setup?.host ?? "x").isEmpty)
    flag("setup claude off", setup?.claudeSort == false && setup?.claudeNotes == false)
    flag("setup advanced empty", setup?.advanced.isEmpty == true)
    flag("setup keeps folder", setup?.meetingsDir == meetingsDir.standardizedFileURL.path)
    flag("naming current", loadNamingScheme().preset == "current")
    flag("cloud gone", !fm.fileExists(atPath: cloudClientsURL().path) && !fm.fileExists(atPath: cloudKeysURL().path))
    flag("canvas gone", loadCanvasAccount() == nil && loadCanvasToken().isEmpty)
    flag("google gone", !fm.fileExists(atPath: lecternGoogleTokenURL(lecternSupportDir).path)
         && loadLecturePicks(lecternSupportDir).isEmpty
         && !fm.fileExists(atPath: lecternSupportDir.appendingPathComponent("google-oauth.keys.json").path))
    flag("upload gone", !fm.fileExists(atPath: lecternSupportDir.appendingPathComponent("schedule-upload.json").path)
         && !fm.fileExists(atPath: lecternSupportDir.appendingPathComponent("classes.json").path)
         && !fm.fileExists(atPath: lecternSupportDir.appendingPathComponent("past-classes.json").path))
    flag("reminder on", defaults.bool(forKey: "reminderOn"))
    flag("reminder 10", defaults.integer(forKey: "reminderMinutes") == 10)
    flag("quality standard", AudioPref.quality == "standard")
    flag("icon amber", AppIcon.palette.id == AppIcon.shipped.id)
    flag("icon auto", AppIcon.look == .auto)
    flag("menu bar on", MenuBarPref.on(MenuBarPref.showKey))
    flag("menu bar mic", MenuBarPref.iconID == "mic")
    flag("hotkey none", HotkeyPref.stored == nil)
    flag("system audio last gone", SystemAudioApps.lastBundleID == nil)
    flag("phone link off", !defaults.bool(forKey: PhoneLinkNames.onKey))
    flag("class colours gone", ClassColours.index("Calculus") == 0)
    flag("class icons gone", ClassIcons.symbol("Calculus") == nil)
    flag("schedule not cleared", !defaults.bool(forKey: "scheduleCleared"))
    flag("transcript stays", fm.fileExists(atPath: transcript.path))
    flag("word list stays", fm.fileExists(atPath: vocab.path))
    flag("classifier rules", launchAgentEnv("meeting-transcriber", "CLASSIFIER") == "rules")
    flag("notes off", launchAgentEnv("meeting-transcriber", "NOTES") == "0")
    flag("transcribe soon", launchAgentEnv("meeting-transcriber", "TRANSCRIBE_WHEN") == (intelMac ? "overnight" : "soon"))
    flag("settle default", launchAgentEnv("meeting-transcriber", "SETTLE_SECONDS").isEmpty)
    flag("host empty", launchAgentEnv("meeting-transcriber.nightly", "ACCURATE_HOST").isEmpty)
    flag("night default", launchAgentEnv("meeting-transcriber.nightly", "NIGHT_START") == "1"
         && launchAgentEnv("meeting-transcriber.nightly", "NIGHT_END") == "7")
    flag("watchdog default", launchAgentEnv("meeting-transcriber.watchdog", "DRAFT_DAYS").isEmpty)
    if let catalog = loadModelCatalog() {
        let rec = recommendedPair(catalog)
        let saved = savedModelChoice()
        flag("models recommended", saved?.fast == rec.fast && saved?.accurate == rec.accurate)
    } else {
        flag("models recommended", savedModelChoice() == nil)
    }

    let window = StatusWindow()
    window.fill(PipelineStatus(health: ["Checking…"]))
    window.dump(toText: out.appendingPathComponent("settings.txt"),
                image: out.appendingPathComponent("settings.png"))
    let settings = (try? String(contentsOf: out.appendingPathComponent("settings.txt"), encoding: .utf8)) ?? ""
    flag("settings reset row", settings.contains("Factory reset…"))
    flag("settings reminder default", settings.contains("10 min after it starts"))
    flag("settings quality default", settings.contains("[popup] Standard (96 kbps)"))

    let failed = lines.contains { $0.hasSuffix(": no") }
    if failed { lines.append("FAILED") } else { lines.append("OK") }
    try? lines.joined(separator: "\n").write(to: out.appendingPathComponent("reset.txt"), atomically: true, encoding: .utf8)
    if failed { fail(lines.filter { $0.hasSuffix(": no") }.joined(separator: "; ")) }
}

// Cloud transcription clients: named API connections the Models page can add, and that the
// pipeline reads from cloud-clients.json. Keys sit in cloud-keys.json (mode 0600), never in the
// clients file. Speaker labels stay on this Mac; only the audio for the assigned pass is sent.
import Cocoa

struct CloudClient: Codable, Equatable {
    var id: String
    var name: String
    var kind: String
    var baseURL: String
    var model: String
    var language: String

    enum CodingKeys: String, CodingKey {
        case id, name, kind, model, language
        case baseURL = "base_url"
    }

    var label: String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.isEmpty { return m.isEmpty ? id : m }
        return m.isEmpty ? n : "\(n) · \(m)"
    }
}

struct CloudStore: Codable, Equatable {
    var draft: String?
    var accurate: String?
    var clients: [CloudClient]

    static let empty = CloudStore(draft: nil, accurate: nil, clients: [])
}

struct CloudPreset {
    let id: String
    let title: String
    let kind: String
    let baseURL: String
    let model: String
}

let cloudPresets: [CloudPreset] = [
    CloudPreset(id: "openai", title: "OpenAI", kind: "openai",
                baseURL: "https://api.openai.com/v1", model: "whisper-1"),
    CloudPreset(id: "groq", title: "Groq", kind: "openai",
                baseURL: "https://api.groq.com/openai/v1", model: "whisper-large-v3"),
    CloudPreset(id: "deepgram", title: "Deepgram", kind: "deepgram",
                baseURL: "https://api.deepgram.com/v1", model: "nova-3"),
    CloudPreset(id: "assemblyai", title: "AssemblyAI", kind: "assemblyai",
                baseURL: "https://api.assemblyai.com", model: "best"),
    CloudPreset(id: "custom", title: "Custom OpenAI-compatible", kind: "openai",
                baseURL: "", model: "whisper-1"),
]

func cloudClientsURL() -> URL {
    if let p = env["CLOUD_CLIENTS"], !p.isEmpty { return URL(fileURLWithPath: p) }
    return lecternSupportDir.appendingPathComponent("cloud-clients.json")
}

func cloudKeysURL() -> URL {
    cloudClientsURL().deletingLastPathComponent().appendingPathComponent("cloud-keys.json")
}

func loadCloudStore() -> CloudStore {
    guard let data = try? Data(contentsOf: cloudClientsURL()),
          let store = try? JSONDecoder().decode(CloudStore.self, from: data) else { return .empty }
    let ids = Set(store.clients.map(\.id))
    return CloudStore(draft: store.draft.flatMap { ids.contains($0) ? $0 : nil },
                      accurate: store.accurate.flatMap { ids.contains($0) ? $0 : nil },
                      clients: store.clients)
}

func saveCloudStore(_ store: CloudStore) {
    let url = cloudClientsURL()
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard let data = try? enc.encode(store) else { return }
    try? data.write(to: url, options: .atomic)
}

func loadCloudKeys() -> [String: String] {
    guard let data = try? Data(contentsOf: cloudKeysURL()),
          let keys = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
    return keys
}

func saveCloudKeys(_ keys: [String: String]) {
    let url = cloudKeysURL()
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let data = try? JSONEncoder().encode(keys) else { return }
    try? data.write(to: url, options: .atomic)
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
}

func cloudClient(id: String?) -> CloudClient? {
    guard let id else { return nil }
    return loadCloudStore().clients.first { $0.id == id }
}

func cloudHasKey(_ id: String) -> Bool {
    !(loadCloudKeys()[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
}

func newCloudClientID() -> String {
    String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased()
}

/// Add or edit a client. Returns the saved client, or nil if the sheet was cancelled or incomplete.
func editCloudClient(_ existing: CloudClient?) -> CloudClient? {
    let alert = NSAlert()
    alert.messageText = existing == nil ? "Add a cloud client" : "Edit cloud client"
    alert.informativeText = "The recording is sent to this client for the pass you assign it to. Speaker labels stay on this Mac. The key is kept in Lectern's folder, not in the clients list."
    alert.addButton(withTitle: existing == nil ? "Add" : "Save")
    alert.addButton(withTitle: "Cancel")

    let name = NSTextField(string: existing?.name ?? "")
    name.placeholderString = "Name"
    let provider = NSPopUpButton()
    for p in cloudPresets { provider.addItem(withTitle: p.title) }
    let key = NSSecureTextField(string: "")
    key.placeholderString = existing == nil ? "API key" : "API key (leave blank to keep the saved key)"
    let model = NSTextField(string: existing?.model ?? cloudPresets[0].model)
    model.placeholderString = "Model"
    let base = NSTextField(string: existing?.baseURL ?? cloudPresets[0].baseURL)
    base.placeholderString = "https://…"
    let language = NSTextField(string: existing?.language ?? "en")
    language.placeholderString = "Language"
    for field in [name, key, model, base, language] {
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: 320).isActive = true
    }

    func presetIndex(for client: CloudClient) -> Int {
        if let i = cloudPresets.firstIndex(where: { $0.kind == client.kind && $0.baseURL == client.baseURL && $0.id != "custom" }) {
            return i
        }
        return cloudPresets.firstIndex { $0.id == "custom" } ?? 0
    }
    let applyPreset = {
        let i = provider.indexOfSelectedItem
        guard cloudPresets.indices.contains(i) else { return }
        let p = cloudPresets[i]
        if p.id != "custom" {
            if existing == nil { name.stringValue = p.title }
            model.stringValue = p.model
            base.stringValue = p.baseURL
        }
        base.isEnabled = p.id == "custom" || p.kind == "openai"
    }
    if let existing {
        provider.selectItem(at: presetIndex(for: existing))
        base.isEnabled = true
    } else {
        applyPreset()
    }
    provider.target = nil
    // NSPopUpButton needs a target; a tiny helper keeps the preset fields in step.
    let watcher = CloudPresetWatcher(provider: provider, apply: applyPreset)
    provider.target = watcher
    provider.action = #selector(CloudPresetWatcher.changed)

    let grid = NSGridView(views: [
        [label("Name"), name],
        [label("Provider"), provider],
        [label("API key"), key],
        [label("Model"), model],
        [label("Base URL"), base],
        [label("Language"), language],
    ])
    grid.rowSpacing = 8
    grid.columnSpacing = 10
    grid.translatesAutoresizingMaskIntoConstraints = false
    let holder = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 210))
    holder.addSubview(grid)
    NSLayoutConstraint.activate([
        grid.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
        grid.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
        grid.topAnchor.constraint(equalTo: holder.topAnchor),
        grid.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
    ])
    alert.accessoryView = holder
    NSApp.activate(ignoringOtherApps: true)
    guard alert.runModal() == .alertFirstButtonReturn else { return nil }

    let trimmedName = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedKey = key.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedModel = model.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedBase = base.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedLang = language.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let preset = cloudPresets[max(0, provider.indexOfSelectedItem)]
    if trimmedName.isEmpty || trimmedModel.isEmpty || trimmedBase.isEmpty {
        return nil
    }
    if existing == nil && trimmedKey.isEmpty { return nil }
    if existing != nil && trimmedKey.isEmpty && !cloudHasKey(existing!.id) { return nil }

    let client = CloudClient(id: existing?.id ?? newCloudClientID(),
                             name: trimmedName, kind: preset.kind,
                             baseURL: trimmedBase, model: trimmedModel,
                             language: trimmedLang.isEmpty ? "en" : trimmedLang)
    var store = loadCloudStore()
    if let i = store.clients.firstIndex(where: { $0.id == client.id }) {
        store.clients[i] = client
    } else {
        store.clients.append(client)
    }
    saveCloudStore(store)
    if !trimmedKey.isEmpty {
        var keys = loadCloudKeys()
        keys[client.id] = trimmedKey
        saveCloudKeys(keys)
    }
    return client
}

func removeCloudClient(_ id: String) {
    var store = loadCloudStore()
    store.clients.removeAll { $0.id == id }
    if store.draft == id { store.draft = nil }
    if store.accurate == id { store.accurate = nil }
    saveCloudStore(store)
    var keys = loadCloudKeys()
    keys.removeValue(forKey: id)
    saveCloudKeys(keys)
}

func assignCloudClient(role: String, id: String?) {
    var store = loadCloudStore()
    if role == "draft" { store.draft = id }
    if role == "accurate" { store.accurate = id }
    saveCloudStore(store)
}

/// `--selftest-cloud <folder>`: save a client, assign it, and write what the Models page would list.
func selftestCloudClients(_ folder: URL) {
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let client = CloudClient(id: "testhost01", name: "Campus Whisper", kind: "openai",
                             baseURL: "https://whisper.example/v1", model: "whisper-1", language: "en")
    saveCloudStore(CloudStore(draft: client.id, accurate: nil, clients: [client]))
    saveCloudKeys([client.id: "secret-key"])
    let store = loadCloudStore()
    let keys = loadCloudKeys()
    var lines = [
        "clients: \(store.clients.map(\.label).joined(separator: ", "))",
        "draft: \(cloudClient(id: store.draft)?.name ?? "this Mac")",
        "accurate: \(cloudClient(id: store.accurate)?.name ?? "this Mac")",
        "key stored: \(keys[client.id] == "secret-key" ? "yes" : "no")",
        "key in clients file: \((try? String(contentsOf: cloudClientsURL(), encoding: .utf8))?.contains("secret-key") == true ? "yes" : "no")",
    ]
    assignCloudClient(role: "accurate", id: client.id)
    lines.append("accurate after assign: \(cloudClient(id: loadCloudStore().accurate)?.name ?? "this Mac")")
    try? lines.joined(separator: "\n").write(to: folder.appendingPathComponent("cloud.txt"), atomically: true, encoding: .utf8)
}

func selftestCloudClientsRemoved(_ folder: URL) {
    removeCloudClient("testhost01")
    let after = loadCloudStore()
    let line = "after remove: \(after.clients.count) \(after.draft ?? "none") \(after.accurate ?? "none")"
    let url = folder.appendingPathComponent("cloud.txt")
    let prev = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    try? (prev + (prev.hasSuffix("\n") || prev.isEmpty ? "" : "\n") + line)
        .write(to: url, atomically: true, encoding: .utf8)
}

private final class CloudPresetWatcher: NSObject {
    let apply: () -> Void
    init(provider: NSPopUpButton, apply: @escaping () -> Void) {
        self.apply = apply
        super.init()
        _ = provider
    }
    @objc func changed() { apply() }
}

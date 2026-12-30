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
    /// Last key check: ok, refused, or unchecked. Nil on clients saved before the check existed.
    var check: String?
    var checkDetail: String?

    enum CodingKeys: String, CodingKey {
        case id, name, kind, model, language, check
        case baseURL = "base_url"
        case checkDetail = "check_detail"
    }

    var label: String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if n.isEmpty { return m.isEmpty ? id : m }
        return m.isEmpty ? n : "\(n) · \(m)"
    }

    var ready: Bool { check == "ok" }

    var readyLabel: String {
        switch check {
        case "ok": return "Ready"
        case "refused": return "Key refused"
        default: return "Not checked"
        }
    }
}

struct CloudStore: Codable, Equatable {
    var draft: String?
    var accurate: String?
    var clients: [CloudClient]

    static let empty = CloudStore(draft: nil, accurate: nil, clients: [])

    /// The client a pass was given, by its name. nil where the pass has none.
    func name(_ id: String?) -> String? { id.map { id in clients.first { $0.id == id }?.name ?? "A cloud client" } }
}

struct CloudPreset {
    let id: String
    let title: String
    let kind: String
    let baseURL: String
    let model: String
    let host: String
    let sent: String
}

let cloudPresets: [CloudPreset] = [
    CloudPreset(id: "openai", title: "OpenAI", kind: "openai",
                baseURL: "https://api.openai.com/v1", model: "gpt-transcribe",
                host: "api.openai.com",
                sent: "Audio for an assigned pass goes to OpenAI. Speaker labels stay on this Mac. For a draft, this Mac also makes its own, because this model gives no times."),
    CloudPreset(id: "groq", title: "Groq", kind: "openai",
                baseURL: "https://api.groq.com/openai/v1", model: "whisper-large-v3",
                host: "api.groq.com",
                sent: "Audio for an assigned pass goes to Groq. Speaker labels stay on this Mac."),
    CloudPreset(id: "deepgram", title: "Deepgram", kind: "deepgram",
                baseURL: "https://api.deepgram.com/v1", model: "nova-3",
                host: "api.deepgram.com",
                sent: "Audio for an assigned pass goes to Deepgram. Speaker labels stay on this Mac."),
    CloudPreset(id: "assemblyai", title: "AssemblyAI", kind: "assemblyai",
                baseURL: "https://api.assemblyai.com", model: "best",
                host: "api.assemblyai.com",
                sent: "Audio for an assigned pass goes to AssemblyAI. Speaker labels stay on this Mac."),
    CloudPreset(id: "custom", title: "Custom OpenAI-compatible", kind: "openai",
                baseURL: "", model: "whisper-1",
                host: "the server you name",
                sent: "Audio for an assigned pass goes to the server you name. Speaker labels stay on this Mac."),
]

struct CloudCheck {
    var status: String
    var detail: String
    var ready: Bool { status == "ok" }
}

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

/// OpenAI shuts whisper-1 down on February 26, 2027, so a client saved with it there gets the model that replaces it.
/// Another server can go by that name for its own model, and keeps it. The JSON itself is changed, so that nothing
/// else in the file is lost. A file Lectern cannot read is left as it is.
func moveOldCloudModels(in url: URL = cloudClientsURL()) {
    guard let data = try? Data(contentsOf: url),
          (try? JSONDecoder().decode(CloudStore.self, from: data)) != nil,
          var file = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          var clients = file["clients"] as? [[String: Any]] else { return }
    var moved = false
    for i in clients.indices where clients[i]["model"] as? String == "whisper-1" {
        guard clients[i]["kind"] as? String == "openai",
              let address = clients[i]["base_url"] as? String, isOpenAIAddress(address) else { continue }
        clients[i]["model"] = "gpt-transcribe"
        moved = true
    }
    guard moved else { return }
    file["clients"] = clients
    guard let out = try? JSONSerialization.data(withJSONObject: file, options: [.prettyPrinted, .sortedKeys]) else { return }
    try? out.write(to: url, options: .atomic)
}

/// https://api.openai.com/v1, also with a slash at the end or capitals in the host.
func isOpenAIAddress(_ address: String) -> Bool {
    guard let url = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
    var path = url.path
    while path.hasSuffix("/") { path.removeLast() }
    return url.scheme?.lowercased() == "https" && url.host?.lowercased() == "api.openai.com"
        && (url.port == nil || url.port == 443) && path == "/v1"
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

func cloudPreset(matching client: CloudClient) -> CloudPreset {
    if let preset = cloudPresets.first(where: { $0.kind == client.kind && $0.baseURL == client.baseURL && $0.id != "custom" }) {
        return preset
    }
    return cloudPresets.first { $0.id == "custom" } ?? cloudPresets[0]
}

func cloudPresetSummary(_ preset: CloudPreset) -> String {
    if preset.id == "custom" {
        return "\(preset.sent) You will enter the server address, model, and key. The usual model is whisper-1."
    }
    return "\(preset.sent) Lectern will use \(preset.model) at \(preset.baseURL)."
}

/// Fields the second step asks for. Known providers need only the key.
func cloudSetupFields(_ preset: CloudPreset) -> [String] {
    preset.id == "custom" ? ["Name", "Base URL", "Model", "API key"] : ["API key"]
}

func cloudSetupGuide() -> [String] {
    var lines = [
        "step 1: pick the provider",
        "step 2: enter only what that provider needs",
        "step 3: check the key and say whether the client is ready to assign",
    ]
    for preset in cloudPresets {
        lines.append("\(preset.id): \(cloudSetupFields(preset).joined(separator: ", "))")
        lines.append("\(preset.id) defaults: \(preset.model.isEmpty ? "none" : preset.model) \(preset.baseURL)")
        lines.append("\(preset.id) sent: \(preset.sent)")
    }
    return lines
}

func checkCloudKey(_ client: CloudClient, key: String) -> CloudCheck {
    let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
        return CloudCheck(status: "refused", detail: "No API key was entered.")
    }
    guard let url = cloudCheckURL(client) else {
        return CloudCheck(status: "unchecked", detail: "The server address is not a valid URL.")
    }
    var request = URLRequest(url: url, timeoutInterval: 20)
    request.httpMethod = "GET"
    request.setValue("Lectern", forHTTPHeaderField: "User-Agent")
    if client.kind == "deepgram" {
        request.setValue("Token \(trimmed)", forHTTPHeaderField: "Authorization")
    } else if client.kind == "assemblyai" {
        request.setValue(trimmed, forHTTPHeaderField: "Authorization")
    } else {
        request.setValue("Bearer \(trimmed)", forHTTPHeaderField: "Authorization")
    }
    let sem = DispatchSemaphore(value: 0)
    var status = 0
    var body = ""
    var failed: String?
    URLSession.shared.dataTask(with: request) { data, response, error in
        if let error { failed = error.localizedDescription }
        status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if let data { body = String(decoding: data, as: UTF8.self) }
        sem.signal()
    }.resume()
    if sem.wait(timeout: .now() + 22) == .timedOut {
        return CloudCheck(status: "unchecked", detail: "The key check timed out.")
    }
    if let failed {
        return CloudCheck(status: "unchecked", detail: failed)
    }
    if status == 401 || status == 403 {
        let snippet = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let extra = snippet.isEmpty ? "" : " \(snippet.prefix(160))"
        return CloudCheck(status: "refused", detail: "The server refused the key (\(status)).\(extra)")
    }
    if (200..<300).contains(status) {
        return CloudCheck(status: "ok", detail: "The key worked.")
    }
    if status == 404 && cloudPreset(matching: client).id == "custom" {
        return CloudCheck(status: "unchecked", detail: "The server has no key-check page. The client was saved, but Lectern could not confirm the key.")
    }
    return CloudCheck(status: "unchecked", detail: "The key check returned \(status == 0 ? "no response" : "\(status)").")
}

func cloudCheckURL(_ client: CloudClient) -> URL? {
    let base = client.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    if client.kind == "deepgram" { return URL(string: base + "/projects") }
    if client.kind == "assemblyai" { return URL(string: base + "/v2/transcript?limit=1") }
    return URL(string: base + "/models")
}

private enum CloudCredentialResult {
    case cancel, back, saved(CloudClient)
}

/// Add or edit a client. Pick the provider first, then only the fields that provider needs.
func editCloudClient(_ existing: CloudClient?) -> CloudClient? {
    var preset = existing.map(cloudPreset(matching:)) ?? cloudPresets[0]
    while true {
        guard let chosen = pickCloudProvider(current: preset, editing: existing != nil) else { return nil }
        preset = chosen
        switch askCloudCredentials(preset: preset, existing: existing) {
        case .cancel: return nil
        case .back: continue
        case .saved(let client):
            showCloudCheckResult(client)
            return client
        }
    }
}

private func pickCloudProvider(current: CloudPreset, editing: Bool) -> CloudPreset? {
    let alert = NSAlert()
    alert.messageText = editing ? "Edit cloud client" : "Add a cloud client"
    alert.informativeText = "Pick the transcription service first. Lectern fills in that service's usual address and model."
    alert.addButton(withTitle: "Continue")
    alert.addButton(withTitle: "Cancel")

    let provider = NSPopUpButton()
    for preset in cloudPresets { provider.addItem(withTitle: preset.title) }
    if let i = cloudPresets.firstIndex(where: { $0.id == current.id }) { provider.selectItem(at: i) }
    let note = wrappingLabel(cloudPresetSummary(current), size: 12, color: .secondaryLabelColor)
    note.translatesAutoresizingMaskIntoConstraints = false
    note.widthAnchor.constraint(equalToConstant: 360).isActive = true
    let watcher = CloudPresetWatcher(provider: provider) {
        let i = provider.indexOfSelectedItem
        if cloudPresets.indices.contains(i) { note.stringValue = cloudPresetSummary(cloudPresets[i]) }
    }
    provider.target = watcher
    provider.action = #selector(CloudPresetWatcher.changed)

    let stack = NSStackView(views: [provider, note])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 8
    stack.translatesAutoresizingMaskIntoConstraints = false
    let holder = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 104))
    holder.addSubview(stack)
    NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
        stack.topAnchor.constraint(equalTo: holder.topAnchor),
        stack.bottomAnchor.constraint(lessThanOrEqualTo: holder.bottomAnchor),
        provider.widthAnchor.constraint(equalToConstant: 360),
    ])
    alert.accessoryView = holder
    NSApp.activate(ignoringOtherApps: true)
    guard alert.runModal() == .alertFirstButtonReturn else { return nil }
    let i = provider.indexOfSelectedItem
    return cloudPresets.indices.contains(i) ? cloudPresets[i] : current
}

private func askCloudCredentials(preset: CloudPreset, existing: CloudClient?) -> CloudCredentialResult {
    while true {
        let alert = NSAlert()
        alert.messageText = preset.title
        alert.informativeText = preset.id == "custom"
            ? "\(preset.sent) Enter the server address, the model, and the key. Lectern will check the key."
            : "\(preset.sent) Lectern will use \(preset.model) at \(preset.baseURL). Paste the API key; Lectern will check it."
        alert.addButton(withTitle: existing == nil ? "Check and add" : "Check and save")
        alert.addButton(withTitle: "Back")
        alert.addButton(withTitle: "Cancel")

        let name = NSTextField(string: existing?.name ?? (preset.id == "custom" ? "" : preset.title))
        name.placeholderString = "Name"
        let base = NSTextField(string: existing.flatMap { cloudPreset(matching: $0).id == "custom" ? $0.baseURL : nil } ?? preset.baseURL)
        base.placeholderString = "https://…"
        let model = NSTextField(string: existing.flatMap { cloudPreset(matching: $0).id == preset.id ? $0.model : nil } ?? preset.model)
        model.placeholderString = "Model"
        let key = NSSecureTextField(string: "")
        key.placeholderString = existing == nil ? "API key" : "API key (leave blank to keep the saved key)"
        for field in [name, base, model, key] {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 320).isActive = true
        }

        var rows: [[NSView]] = []
        if preset.id == "custom" {
            rows += [[label("Name"), name], [label("Base URL"), base], [label("Model"), model]]
        }
        rows.append([label("API key"), key])
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 8
        grid.columnSpacing = 10
        grid.translatesAutoresizingMaskIntoConstraints = false
        let height: CGFloat = preset.id == "custom" ? 140 : 36
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: height))
        holder.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            grid.topAnchor.constraint(equalTo: holder.topAnchor),
            grid.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
        ])
        alert.accessoryView = holder
        NSApp.activate(ignoringOtherApps: true)
        let answer = alert.runModal()
        if answer == .alertSecondButtonReturn { return .back }
        if answer != .alertFirstButtonReturn { return .cancel }

        let trimmedKey = key.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let keptKey = existing.flatMap { loadCloudKeys()[$0.id] } ?? ""
        let keyToCheck = trimmedKey.isEmpty ? keptKey : trimmedKey
        let trimmedName = (preset.id == "custom" ? name.stringValue : preset.title)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBase = (preset.id == "custom" ? base.stringValue : preset.baseURL)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = (preset.id == "custom" ? model.stringValue : preset.model)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedName.isEmpty || trimmedBase.isEmpty || trimmedModel.isEmpty || keyToCheck.isEmpty {
            cloudAlert("Missing details", preset.id == "custom"
                       ? "A custom server needs a name, a base URL, a model, and an API key."
                       : "Paste the API key for \(preset.title).")
            continue
        }

        var client = CloudClient(id: existing?.id ?? newCloudClientID(),
                                 name: trimmedName, kind: preset.kind,
                                 baseURL: trimmedBase, model: trimmedModel, language: "en",
                                 check: nil, checkDetail: nil)
        let result = checkCloudKey(client, key: keyToCheck)
        if result.status == "refused" {
            cloudAlert("The key was refused", "\(result.detail) The client was not saved.")
            continue
        }
        client.check = result.status
        client.checkDetail = result.detail
        saveCloudClient(client, key: trimmedKey.isEmpty ? nil : trimmedKey)
        return .saved(client)
    }
}

func saveCloudClient(_ client: CloudClient, key: String?) {
    var store = loadCloudStore()
    if let i = store.clients.firstIndex(where: { $0.id == client.id }) {
        store.clients[i] = client
    } else {
        store.clients.append(client)
    }
    saveCloudStore(store)
    if let key, !key.isEmpty {
        var keys = loadCloudKeys()
        keys[client.id] = key
        saveCloudKeys(keys)
    }
}

private func showCloudCheckResult(_ client: CloudClient) {
    if client.ready {
        cloudAlert("\(client.name) is ready", "The key worked. Assign this client to the draft or the accurate pass in Settings → Models.")
    } else {
        cloudAlert("\(client.name) is not ready", client.checkDetail ?? "Lectern could not confirm the key. The client was saved, but it is not marked ready to assign.")
    }
}

private func cloudAlert(_ title: String, _ detail: String) {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = detail
    alert.addButton(withTitle: "OK")
    NSApp.activate(ignoringOtherApps: true)
    alert.runModal()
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

/// `--selftest-cloud <folder>`: save a client, assign it, and write what the Models page would list. Each file in
/// <folder>/saved is a clients file from before, and is treated as a launch treats the real one.
func selftestCloudClients(_ folder: URL) {
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let client = CloudClient(id: "testhost01", name: "Campus Whisper", kind: "openai",
                             baseURL: "https://whisper.example/v1", model: "whisper-1", language: "en",
                             check: "ok", checkDetail: "The key worked.")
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
        "ready: \(store.clients.first?.readyLabel ?? "none")",
    ]
    assignCloudClient(role: "accurate", id: client.id)
    lines.append("accurate after assign: \(cloudClient(id: loadCloudStore().accurate)?.name ?? "this Mac")")
    let saved = folder.appendingPathComponent("saved")
    for file in (try? FileManager.default.contentsOfDirectory(atPath: saved.path)) ?? [] {
        moveOldCloudModels(in: saved.appendingPathComponent(file))
    }
    try? lines.joined(separator: "\n").write(to: folder.appendingPathComponent("cloud.txt"), atomically: true, encoding: .utf8)
    try? cloudSetupGuide().joined(separator: "\n").write(to: folder.appendingPathComponent("setup.txt"), atomically: true, encoding: .utf8)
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

/// `--selftest-cloud-check <base> <key> <out>`: check a mock OpenAI-compatible key and write the result.
func selftestCloudCheck(base: String, key: String, out: URL) {
    let client = CloudClient(id: "check", name: "Mock", kind: "openai",
                             baseURL: base, model: "whisper-1", language: "en")
    let result = checkCloudKey(client, key: key)
    try? "\(result.status)\n\(result.detail)\n".write(to: out, atomically: true, encoding: .utf8)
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

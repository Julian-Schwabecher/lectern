// Canvas: paste a school URL and an access token, list the classes that token can see,
// and write a word list per class from that class's documents. The token sits in
// canvas-token.json (mode 0600). Course files are saved under Meetings/Canvas/<class>/
// on this Mac so slide matching can use the PDFs; nothing is sent anywhere except the
// Canvas site the token belongs to.
import Cocoa
import PDFKit

struct CanvasCourse: Codable, Equatable {
    var id: Int
    var name: String
    var code: String
    var className: String
}

struct CanvasAccount: Codable, Equatable {
    var url: String
    var user: String
    var courses: [CanvasCourse]
    /// Canvas course ids the user removed because they are not a class.
    var ignored: [Int] = []

    private enum CodingKeys: String, CodingKey {
        case url, user, courses, ignored
    }

    init(url: String, user: String, courses: [CanvasCourse], ignored: [Int] = []) {
        self.url = url
        self.user = user
        self.courses = courses
        self.ignored = ignored
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decode(String.self, forKey: .url)
        user = try c.decode(String.self, forKey: .user)
        courses = try c.decode([CanvasCourse].self, forKey: .courses)
        ignored = try c.decodeIfPresent([Int].self, forKey: .ignored) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(url, forKey: .url)
        try c.encode(user, forKey: .user)
        try c.encode(courses, forKey: .courses)
        try c.encode(ignored, forKey: .ignored)
    }
}

enum CanvasError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let s): return s }
    }
}

func canvasAccountURL() -> URL {
    if let p = env["CANVAS_FILE"], !p.isEmpty { return URL(fileURLWithPath: p) }
    return lecternSupportDir.appendingPathComponent("canvas.json")
}

func canvasTokenURL() -> URL {
    if let p = env["CANVAS_TOKEN_FILE"], !p.isEmpty { return URL(fileURLWithPath: p) }
    return canvasAccountURL().deletingLastPathComponent().appendingPathComponent("canvas-token.json")
}

func loadCanvasAccount() -> CanvasAccount? {
    guard let data = try? Data(contentsOf: canvasAccountURL()),
          let account = try? JSONDecoder().decode(CanvasAccount.self, from: data),
          !account.url.isEmpty else { return nil }
    return account
}

func saveCanvasAccount(_ account: CanvasAccount) {
    let url = canvasAccountURL()
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard let data = try? enc.encode(account) else { return }
    try? data.write(to: url, options: .atomic)
}

func loadCanvasToken() -> String {
    guard let data = try? Data(contentsOf: canvasTokenURL()),
          let obj = try? JSONDecoder().decode([String: String].self, from: data) else { return "" }
    return (obj["token"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
}

func saveCanvasToken(_ token: String) {
    let url = canvasTokenURL()
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let data = try? JSONEncoder().encode(["token": token]) else { return }
    try? data.write(to: url, options: .atomic)
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
}

func clearCanvas() {
    try? FileManager.default.removeItem(at: canvasAccountURL())
    try? FileManager.default.removeItem(at: canvasTokenURL())
}

func canvasConnected() -> Bool {
    loadCanvasAccount() != nil && !loadCanvasToken().isEmpty
}

/// School site: `q.utoronto.ca` or a full URL. http is only for a mock on this Mac.
func canvasOrigin(_ raw: String) -> URL? {
    var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.isEmpty { return nil }
    if !s.contains("://") { s = "https://" + s }
    guard var parts = URLComponents(string: s), let host = parts.host, !host.isEmpty else { return nil }
    let scheme = (parts.scheme ?? "https").lowercased()
    let local = host == "127.0.0.1" || host == "localhost"
    if scheme == "https" || (scheme == "http" && local) {
        parts.scheme = scheme
        parts.path = ""
        parts.query = nil
        parts.fragment = nil
        parts.user = nil
        parts.password = nil
        return parts.url
    }
    return nil
}

func canvasCleanToken(_ raw: String) -> String {
    var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.lowercased().hasPrefix("bearer ") { s = String(s.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
    return s
}

func canvasSafeName(_ raw: String) -> String? {
    var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    for ch in ["/", ":", "\\"] { s = s.replacingOccurrences(of: ch, with: " ") }
    s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    return sanitizedClassName(s)
}

/// The code of a course, as a timetable names it: "MATH101-01", "Math 101" and "F26 MATH-101-01" are MATH101. A term ("FA26",
/// "Fall 2026"), a section and a year at school ("Grade 11") are none.
func canvasCourseCode(_ raw: String) -> String {
    // "MATH_V 100" is MATH100, taught in Vancouver.
    let parts = raw.replacingOccurrences(of: #"_[A-Z](?=[ -]?\d)"#, with: "", options: .regularExpression).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    let none = #"^(?:(?:FA|FALL|AU|AUT|WI|WN|WIN|SP|SPR|SU|SUM|FS|SS|WS|US|FW|AY|CLASS|JAN|FEB|MAR|APR|MAY|JUN|JUNE|JUL|JULY|AUG|SEP|SEPT|OCT|NOV|DEC)(?:\d{2}|20[2-9]\d)"#
        + #"|SEC(?:\d{2}|0\d+)|(?:TERM|LEC|TUT|LAB|PRA|SEM|ROOM|GRADE|YEAR|GROUP|LEVEL|UNIT|WEEK|BLOCK|OF|FOR|IN|IX)\d+)$"#
    // "MATH 1A", and "MATH 1" when the subject is a usual one: "ALGEBRA 2" and "SPANISH 3" are the names of classes at a school.
    let few = #"^(?!(?:TERM|LEC|TUT|LAB|DIS|PRA|SEM|SECT?|PER|HALL|COURSE|ROOM|GRADE|YEAR|GROUP|LEVEL|UNIT|WEEK|BLOCK|SECTION|PERIOD|PART|PHASE|MODULE|COHORT|CLASS|DAY|TRACK|CALC|SEMESTER|QUARTER|SPRING|SUMMER|FALL|WINTER)\d)"#
        + #"(?:[A-Z]{2,8}[1-9][A-Z]{1,2}|(?:MATH|PHYS|CHEM|BIOL|STAT|ECON|PSYC|PSYCH|HIST|ENGL|PHIL|ASTR|GEOG|GEOL|MCB|CS)[1-9])$"#
    func usable(_ code: String) -> Bool {
        (isCourseCode(code) || isLongCourseCode(code)) && code.range(of: none, options: .regularExpression) == nil || code.range(of: few, options: .regularExpression) != nil
    }
    // Two parts can be a code when none is one by itself. A word in small letters needs a number that is one of a course: "Math 101", not "Year 10" or "Psych 2026".
    let pairs = zip(parts, parts.dropFirst()).filter { word, number in
        word.count > 1 && word.allSatisfy(\.isLetter) && number.first?.isNumber == true
            && (word == word.uppercased() || number.range(of: #"^(?!20[2-9]\d$)[1-9](?:\d{2,3}[A-Za-z]?|[A-Z]{1,2})$"#, options: .regularExpression) != nil)
    }.map { $0 + $1 }
    if let code = (parts + pairs).map({ $0.uppercased() }).first(where: usable) { return plainCourseCode(code) }
    // "18.06", "6.S081 Fall 2026", "F26-15-112-A": first, or right behind the term. "12.24.2026" is a date.
    let bare = raw.uppercased().replacingOccurrences(of: #"^\W*(?:(?:F|S|W|M|FA|FALL|SP|SPR|SPRING|SU|SUM|SUMMER|WI|WIN|WINTER|AU|AUT) ?(?:20)?\d\d|(?:20)?\d\d(?:F|S|W|FA|SP|SU|WI|AU))[-_: ]+"#, with: "", options: .regularExpression)
    let code = bare.range(of: #"^[^-_: ]+(?:-\d{3}[A-Z]?)?(?![A-Z\d])"#, options: .regularExpression).map { String(bare[$0]) } ?? ""
    return isNumberCourseCode(code) ? code : ""
}

func canvasClassName(code: String, name: String, id: Int, taken: Set<String>) -> String {
    let base = canvasSafeName(code.isEmpty ? name : code) ?? "Course \(id)"
    if !taken.contains(base) { return base }
    return canvasSafeName("\(base) \(id)") ?? "Course \(id)"
}

func canvasStripHTML(_ html: String) -> String {
    var s = html.replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
    s = s.replacingOccurrences(of: #"(?i)</(p|div|li|h[1-6]|tr|section|article)>"#, with: "\n", options: .regularExpression)
    s = s.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
    let entities = ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'"]
    for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
    s = s.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
    return s
}

func canvasPDFText(_ url: URL, pages: Int = 40) -> String {
    guard let doc = PDFDocument(url: url) else { return "" }
    var chunks: [String] = []
    for i in 0..<min(doc.pageCount, pages) {
        if let text = doc.page(at: i)?.string, !text.isEmpty { chunks.append(text) }
    }
    return chunks.joined(separator: "\n")
}

func unzipText(_ archive: URL, _ member: String) -> String? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
    p.arguments = ["-p", archive.path, member]
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { return nil }
    return String(data: data, encoding: .utf8)
}

/// The slides of a PowerPoint file, in one go: starting unzip for each slide took far longer than reading them. nil when
/// unzip could not do that, because the file is damaged or has no slides.
private func slidesAtOnce(_ archive: URL) -> [String]? {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lectern-slides-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
    p.arguments = ["-qq", "-o", archive.path, "ppt/slides/slide*.xml", "-d", folder.path]
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    let ended = DispatchSemaphore(value: 0)   // waitUntilExit would let the window's timers run in between
    p.terminationHandler = { _ in ended.signal() }
    do { try p.run() } catch { return nil }
    ended.wait()
    guard p.terminationStatus == 0 else { return nil }
    var slides: [String] = []
    while slides.count < 40, let data = try? Data(contentsOf: folder.appendingPathComponent("ppt/slides/slide\(slides.count + 1).xml")),
          let xml = String(data: data, encoding: .utf8) { slides.append(xml) }
    return slides
}

func canvasOfficeText(_ url: URL) -> String {
    let ext = url.pathExtension.lowercased()
    if ext == "docx" {
        return canvasStripHTML(unzipText(url, "word/document.xml") ?? "")
    }
    if ext == "pptx" {
        if let slides = slidesAtOnce(url) { return slides.map(canvasStripHTML).joined(separator: "\n") }
        var chunks: [String] = []
        for i in 1...40 {
            guard let xml = unzipText(url, "ppt/slides/slide\(i).xml") else { break }
            chunks.append(canvasStripHTML(xml))
        }
        return chunks.joined(separator: "\n")
    }
    return ""
}

func canvasFileText(_ url: URL) -> String {
    let ext = url.pathExtension.lowercased()
    switch ext {
    case "pdf": return canvasPDFText(url)
    case "docx", "pptx": return canvasOfficeText(url)
    case "html", "htm":
        return canvasStripHTML((try? String(contentsOf: url, encoding: .utf8)) ?? "")
    case "rtf":
        if let data = try? Data(contentsOf: url),
           let attr = try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf],
                                              documentAttributes: nil) {
            return attr.string
        }
        return ""
    default:
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }
}

/// Meetings/Canvas/<class>/ : PDFs in Slides/, other documents in Resources/.
func canvasClassDir(_ course: CanvasCourse) -> URL {
    meetingsDir.appendingPathComponent("Canvas").appendingPathComponent(course.className)
}

func canvasStoredName(_ raw: String, ext: String) -> String {
    var name = URL(fileURLWithPath: raw).lastPathComponent
        .replacingOccurrences(of: "/", with: "-")
        .replacingOccurrences(of: ":", with: "-")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    if name.isEmpty || name == "." || name == ".." { name = "file" }
    if URL(fileURLWithPath: name).pathExtension.isEmpty { name += ".\(ext)" }
    return name
}

func canvasPlace(_ dir: URL, _ name: String, used: inout Set<String>) -> URL {
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var candidate = name
    var i = 2
    let stem = URL(fileURLWithPath: name).deletingPathExtension().lastPathComponent
    let ext = URL(fileURLWithPath: name).pathExtension
    while used.contains(candidate.lowercased()) {
        candidate = ext.isEmpty ? "\(stem)-\(i)" : "\(stem)-\(i).\(ext)"
        i += 1
    }
    used.insert(candidate.lowercased())
    return dir.appendingPathComponent(candidate)
}

func canvasDocExt(_ name: String, contentType: String) -> String? {
    let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
    let ok = ["pdf", "txt", "md", "text", "html", "htm", "docx", "pptx", "rtf", "csv"]
    if ok.contains(ext) { return ext }
    let t = contentType.lowercased()
    if t.contains("pdf") { return "pdf" }
    if t.contains("html") { return "html" }
    if t.contains("wordprocessingml") { return "docx" }
    if t.contains("presentationml") { return "pptx" }
    if t.hasPrefix("text/") { return "txt" }
    return nil
}

// MARK: HTTP

private func canvasRaw(_ url: URL, token: String, timeout: TimeInterval = 30) throws -> (Data, HTTPURLResponse) {
    var req = URLRequest(url: url, timeoutInterval: timeout)
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    req.setValue("application/json", forHTTPHeaderField: "Accept")
    let sem = DispatchSemaphore(value: 0)
    var result: Result<(Data, HTTPURLResponse), Error>!
    URLSession.shared.dataTask(with: req) { data, resp, err in
        defer { sem.signal() }
        if let err { result = .failure(err); return }
        guard let data, let http = resp as? HTTPURLResponse else {
            result = .failure(CanvasError.message("Canvas sent no reply."))
            return
        }
        result = .success((data, http))
    }.resume()
    sem.wait()
    return try result.get()
}

private func canvasMessage(_ data: Data, status: Int) -> String {
    if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        if let m = obj["message"] as? String, !m.isEmpty { return m }
        if let errs = obj["errors"] as? [[String: Any]], let m = errs.first?["message"] as? String { return m }
    }
    if status == 401 { return "Canvas rejected the token." }
    if status == 403 { return "This token cannot read that." }
    if status == 404 { return "That Canvas address was not found." }
    return "Canvas returned \(status)."
}

func canvasURL(_ origin: URL, path: String, query: String? = nil) -> URL {
    var base = origin.absoluteString
    if base.hasSuffix("/") { base.removeLast() }
    let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path
    var s = "\(base)/api/v1/\(trimmed)"
    if let query, !query.isEmpty { s += "?\(query)" }
    return URL(string: s)!
}

func canvasAPI(_ origin: URL, path: String, token: String) throws -> Any {
    let url = canvasURL(origin, path: path, query: "per_page=50")
    let (data, http) = try canvasRaw(url, token: token)
    guard (200..<300).contains(http.statusCode) else {
        throw CanvasError.message(canvasMessage(data, status: http.statusCode))
    }
    return try JSONSerialization.jsonObject(with: data)
}

func canvasNext(_ http: HTTPURLResponse) -> URL? {
    guard let link = http.value(forHTTPHeaderField: "Link") else { return nil }
    for part in link.split(separator: ",") {
        let bits = part.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        guard bits.count >= 2, bits[1].contains("rel=\"next\"") || bits[1].contains("rel=next") else { continue }
        let raw = bits[0].trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
        return URL(string: raw)
    }
    return nil
}

func canvasList(_ origin: URL, path: String, token: String, query: String = "per_page=50") throws -> [[String: Any]] {
    var url: URL? = canvasURL(origin, path: path, query: query)
    var all: [[String: Any]] = []
    var hops = 0
    while let u = url, hops < 20 {
        hops += 1
        let (data, http) = try canvasRaw(u, token: token)
        guard (200..<300).contains(http.statusCode) else {
            throw CanvasError.message(canvasMessage(data, status: http.statusCode))
        }
        if let arr = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            all.append(contentsOf: arr)
        }
        url = canvasNext(http)
    }
    return all
}

func canvasDownload(_ url: URL, token: String, dest: URL) throws {
    let (data, http) = try canvasRaw(url, token: token, timeout: 60)
    guard (200..<300).contains(http.statusCode) else {
        throw CanvasError.message(canvasMessage(data, status: http.statusCode))
    }
    try data.write(to: dest, options: .atomic)
}

// MARK: connect and classes

func canvasUser(origin: URL, token: String) throws -> String {
    guard let obj = try canvasAPI(origin, path: "users/self", token: token) as? [String: Any] else {
        throw CanvasError.message("Canvas did not say who this token belongs to.")
    }
    let name = (obj["name"] as? String) ?? (obj["short_name"] as? String) ?? ""
    return name.trimmingCharacters(in: .whitespacesAndNewlines)
}

/// The courses the token can see. One that is known already keeps its class, so nothing is filed under a second name.
func canvasCourses(origin: URL, token: String, ignoring: Set<Int> = [], known: [CanvasCourse] = []) throws -> [CanvasCourse] {
    let rows = try canvasList(origin, path: "courses", token: token,
                              query: "enrollment_state=active&include[]=term&per_page=50")
    let before = Dictionary(known.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    var taken = Set(rows.compactMap { ($0["id"] as? Int).flatMap { before[$0]?.className } })
    var out: [CanvasCourse] = []
    for row in rows {
        if (row["access_restricted_by_date"] as? Bool) == true { continue }
        let state = (row["workflow_state"] as? String) ?? "available"
        if state == "deleted" || state == "completed" { continue }
        guard let id = row["id"] as? Int else { continue }
        if ignoring.contains(id) { continue }
        let name = ((row["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let code = before[id]?.code ?? canvasCourseCode((row["course_code"] as? String) ?? "")
        if name.isEmpty && code.isEmpty { continue }
        let className = before[id]?.className ?? canvasClassName(code: code, name: name, id: id, taken: taken)
        taken.insert(className)
        out.append(CanvasCourse(id: id, name: name.isEmpty ? className : name, code: code, className: className))
        if out.count >= 24 { break }
    }
    return out.sorted { $0.className.localizedCaseInsensitiveCompare($1.className) == .orderedAscending }
}

func connectCanvas(url rawURL: String, token rawToken: String) throws -> CanvasAccount {
    guard let origin = canvasOrigin(rawURL) else {
        throw CanvasError.message("A Canvas address looks like https://canvas.school.edu.")
    }
    let token = canvasCleanToken(rawToken)
    if token.isEmpty { throw CanvasError.message("Paste the access token from Canvas.") }
    let user = try canvasUser(origin: origin, token: token)
    let previous = loadCanvasAccount()
    let same = previous?.url == origin.absoluteString ? previous : nil
    let ignored = same?.ignored ?? []
    let courses = try canvasCourses(origin: origin, token: token, ignoring: Set(ignored), known: same?.courses ?? [])
    let account = CanvasAccount(url: origin.absoluteString, user: user, courses: courses, ignored: ignored)
    saveCanvasToken(token)
    saveCanvasAccount(account)
    return account
}

func refreshCanvasCourses() throws -> CanvasAccount {
    guard var account = loadCanvasAccount(), let origin = canvasOrigin(account.url) else {
        throw CanvasError.message("Connect Canvas first.")
    }
    let token = loadCanvasToken()
    if token.isEmpty { throw CanvasError.message("Connect Canvas first.") }
    account.user = try canvasUser(origin: origin, token: token)
    account.courses = try canvasCourses(origin: origin, token: token, ignoring: Set(account.ignored), known: account.courses)
    saveCanvasAccount(account)
    return account
}

/// Drop a pulled Canvas course that is not a class. Check classes will not bring it back.
func removeCanvasCourse(id: Int) -> CanvasAccount? {
    guard var account = loadCanvasAccount(),
          let course = account.courses.first(where: { $0.id == id }) else { return loadCanvasAccount() }
    account.courses.removeAll { $0.id == id }
    if !account.ignored.contains(id) { account.ignored.append(id) }
    saveCanvasAccount(account)
    let folder = canvasClassDir(course)
    try? FileManager.default.removeItem(at: folder)
    let vocab = vocabDir.appendingPathComponent("\(course.className).txt")
    if let text = try? String(contentsOf: vocab, encoding: .utf8), !vocabIsNoClass(text) {
        try? FileManager.default.removeItem(at: vocab)
    }
    return account
}

// MARK: documents and word lists

private let canvasDocLimit = 40
private let canvasPageLimit = 20
private let canvasFileCap = 15_000_000

func canvasCourseDocuments(origin: URL, token: String, course: CanvasCourse) -> [DocumentChunk] {
    var chunks: [DocumentChunk] = []
    let root = canvasClassDir(course)
    let slides = root.appendingPathComponent("Slides")
    let resources = root.appendingPathComponent("Resources")
    try? FileManager.default.createDirectory(at: slides, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
    var usedSlides = Set<String>()
    var usedResources = Set<String>()
    if let obj = try? canvasAPI(origin, path: "courses/\(course.id)", token: token) as? [String: Any],
       let syllabus = obj["syllabus_body"] as? String, !syllabus.isEmpty {
        let dest = root.appendingPathComponent("syllabus.html")
        try? syllabus.write(to: dest, atomically: true, encoding: .utf8)
        let text = canvasStripHTML(syllabus)
        if !text.isEmpty { chunks.append(DocumentChunk(source: .syllabus, name: "syllabus.html", text: text)) }
    }
    if let files = try? canvasList(origin, path: "courses/\(course.id)/files", token: token) {
        var n = 0
        for file in files {
            if n >= canvasDocLimit { break }
            if (file["locked"] as? Bool) == true || (file["hidden"] as? Bool) == true { continue }
            let name = (file["display_name"] as? String) ?? (file["filename"] as? String) ?? "file"
            let type = (file["content-type"] as? String) ?? (file["content_type"] as? String) ?? ""
            guard let ext = canvasDocExt(name, contentType: type) else { continue }
            let size = (file["size"] as? Int) ?? 0
            if size > canvasFileCap { continue }
            guard let href = file["url"] as? String, let url = URL(string: href) else { continue }
            let stored = canvasStoredName(name, ext: ext)
            let dest = ext == "pdf"
                ? canvasPlace(slides, stored, used: &usedSlides)
                : canvasPlace(resources, stored, used: &usedResources)
            do { try canvasDownload(url, token: token, dest: dest) } catch { continue }
            n += 1
            let text = documentText(dest)
            if text.isEmpty { continue }
            let syllabusName = name.lowercased().contains("syllabus")
            chunks.append(DocumentChunk(source: syllabusName ? .syllabus : .canvas, name: dest.lastPathComponent, text: text))
        }
    }
    if let pages = try? canvasList(origin, path: "courses/\(course.id)/pages", token: token) {
        for page in pages.prefix(canvasPageLimit) {
            guard let slug = page["url"] as? String, !slug.isEmpty else { continue }
            let encoded = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? slug
            guard let obj = try? canvasAPI(origin, path: "courses/\(course.id)/pages/\(encoded)", token: token) as? [String: Any],
                  let body = obj["body"] as? String, !body.isEmpty else { continue }
            let dest = canvasPlace(resources, canvasStoredName(slug, ext: "html"), used: &usedResources)
            try? body.write(to: dest, atomically: true, encoding: .utf8)
            let text = canvasStripHTML(body)
            if text.isEmpty { continue }
            let syllabusName = slug.lowercased().contains("syllabus")
            chunks.append(DocumentChunk(source: syllabusName ? .syllabus : .canvas, name: dest.lastPathComponent, text: text))
        }
    }
    return chunks
}

func canvasCourseText(origin: URL, token: String, course: CanvasCourse) -> String {
    canvasCourseDocuments(origin: origin, token: token, course: course).map(\.text).joined(separator: "\n")
}

/// Terms that appear in only one class. A word two courses share cannot tell them apart.
func uniqueClassTerms(_ byClass: [String: [String]]) -> [String: [String]] {
    var counts: [String: Int] = [:]
    for terms in byClass.values {
        for key in Set(terms.map { $0.lowercased() }) {
            counts[key, default: 0] += 1
        }
    }
    var out: [String: [String]] = [:]
    for (cls, terms) in byClass {
        out[cls] = terms.filter { counts[$0.lowercased()] == 1 }
    }
    return out
}

func canvasMatchLine(_ course: CanvasCourse) -> [String] {
    var names: [String] = []
    var seen = Set<String>()
    for raw in [course.code, course.name, course.className] {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { continue }
        let key = t.lowercased()
        if seen.contains(key) { continue }
        seen.insert(key)
        names.append(t)
    }
    return names
}

func existingVocabTerms(_ text: String) -> Set<String> {
    var out = Set<String>()
    for line in listLines(text) {
        let s = line.trimmingCharacters(in: .whitespaces)
        if s.isEmpty || s.hasPrefix("#") || s.hasPrefix("@") { continue }
        let term = s.split(separator: ":").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? s
        if !term.isEmpty { out.insert(term.lowercased()) }
    }
    return out
}

func writeCanvasWordList(_ course: CanvasCourse, terms: [(term: String, source: DictionarySource)], vocab: URL) throws -> String {
    try FileManager.default.createDirectory(at: vocab, withIntermediateDirectories: true)
    return try mergeDictionaryTerms(course.className, gathered: terms,
                                    match: canvasMatchLine(course), about: course.name)
}

func canvasSavedFileCount() -> Int {
    let root = meetingsDir.appendingPathComponent("Canvas")
    guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return 0 }
    var n = 0
    while let item = en.nextObject() as? URL {
        if (try? item.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { n += 1 }
    }
    return n
}

func buildCanvasWordLists(progress: ((String) -> Void)? = nil) throws -> [String] {
    guard let account = loadCanvasAccount(), let origin = canvasOrigin(account.url) else {
        throw CanvasError.message("Connect Canvas first.")
    }
    let token = loadCanvasToken()
    if token.isEmpty { throw CanvasError.message("Connect Canvas first.") }
    let courses = account.courses.isEmpty
        ? try canvasCourses(origin: origin, token: token, ignoring: Set(account.ignored))
        : account.courses
    if courses.isEmpty { throw CanvasError.message("This token sees no classes.") }
    var byClass: [String: [String]] = [:]
    var sourced: [String: [(term: String, source: DictionarySource)]] = [:]
    for (i, course) in courses.enumerated() {
        progress?("Pulling documents for \(course.className) (\(i + 1) of \(courses.count))…")
        let chunks = canvasCourseDocuments(origin: origin, token: token, course: course)
        let gathered = gatheredTerms(from: chunks)
        sourced[course.className] = gathered
        byClass[course.className] = gathered.map(\.term)
    }
    progress?("Writing word lists…")
    let unique = uniqueClassTerms(byClass)
    var notes: [String] = []
    for course in courses {
        let keep = Set((unique[course.className] ?? []).map { $0.lowercased() })
        let terms = (sourced[course.className] ?? []).filter { keep.contains($0.term.lowercased()) }
        do {
            notes.append(try writeCanvasWordList(course, terms: terms, vocab: vocabDir))
        } catch {
            notes.append("\(course.className): could not write the word list (\(error.localizedDescription)).")
        }
    }
    return notes
}

/// `--selftest-canvas <base> <token> <folder>`: connect to a mock Canvas, list classes, write unique word lists.
func selftestCanvas(base: String, token: String, folder: URL) {
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: vocabDir, withIntermediateDirectories: true)
    var lines: [String] = []
    let written = ["MATH 101", "MATH101-01", "Math-101", "F26 MATH-101-01", "FA26 MATH 101", "Fall 2026 MATH 101", "MATH.1300.201", "CS 61A", "MAT186H1 F LEC0101", "FS2026-CS-1570-101",
                   "COMPSCI 1026A 001 FW26", "MATH 1ZA3 C01", "MATH_V 100 2026W1", "LEC 001", "Calculus I", "Grade 11 Physics", "Class of 2030",
                   "MATH 1A", "Math 1A-LEC-001", "CHEM 1AL DIS 101", "PHYS 2 Fall 2026", "18.06", "FA26 6.S081", "21M.301 (Spring 2026)", "F26-15-112-A", "Algebra 2", "SPANISH 3", "Section 1B", "Week 3.10 notes",
                   "12.24.2026", "2.105.1 Lab"]
    lines.append("codes: \(written.map { canvasCourseCode($0).isEmpty ? "-" : canvasCourseCode($0) }.joined(separator: " "))")
    do {
        let account = try connectCanvas(url: base, token: token)
        lines.append("user: \(account.user)")
        lines.append("url: \(account.url)")
        lines.append("classes: \(account.courses.map(\.className).joined(separator: ", "))")
        lines.append("token stored: \(loadCanvasToken() == canvasCleanToken(token) ? "yes" : "no")")
        let saved = (try? String(contentsOf: canvasAccountURL(), encoding: .utf8)) ?? ""
        lines.append("token in account file: \(saved.contains(canvasCleanToken(token)) ? "yes" : "no")")
        lines.append("files after connect: \(canvasSavedFileCount())")
        let notes = try buildCanvasWordLists()
        lines.append("files: \(canvasSavedFileCount())")
        lines.append(contentsOf: notes)
        let refreshed = try refreshCanvasCourses()
        lines.append("refreshed: \(refreshed.courses.count)")
        var older = refreshed   // connected by a Lectern that did not know this code
        older.courses[0].code = ""
        older.courses[0].className = "General Chemistry"
        saveCanvasAccount(older)
        lines.append("known: \(try refreshCanvasCourses().courses.map(\.className).joined(separator: ", "))")
        saveCanvasAccount(refreshed)
    } catch {
        lines.append("error: \(error.localizedDescription)")
    }
    try? lines.joined(separator: "\n").write(to: folder.appendingPathComponent("canvas.txt"), atomically: true, encoding: .utf8)
}

/// `--selftest-canvas-remove <class> <folder>`: drop a pulled course and check it stays gone.
func selftestCanvasRemove(className: String, folder: URL) {
    var lines: [String] = []
    do {
        guard let course = loadCanvasAccount()?.courses.first(where: { $0.className == className }) else {
            throw CanvasError.message("no class \(className)")
        }
        let after = removeCanvasCourse(id: course.id)
        lines.append("after remove: \(after?.courses.map(\.className).joined(separator: ", ") ?? "")")
        let again = try refreshCanvasCourses()
        lines.append("after refresh: \(again.courses.map(\.className).joined(separator: ", "))")
        lines.append("removed vocab: \(FileManager.default.fileExists(atPath: vocabDir.appendingPathComponent("\(className).txt").path) ? "yes" : "no")")
        lines.append("removed files: \(FileManager.default.fileExists(atPath: meetingsDir.appendingPathComponent("Canvas/\(className)").path) ? "yes" : "no")")
    } catch {
        lines.append("error: \(error.localizedDescription)")
    }
    try? lines.joined(separator: "\n").write(to: folder.appendingPathComponent("canvas-remove.txt"), atomically: true, encoding: .utf8)
}

// The language of a class. It is a line in the class's word list, "@language: fr", which transcribe_meetings.py reads for
// every recording (languages.py). Without it a class is in English. A transcript in another language says so in its JSON.
//
// Which languages a model writes is in models.json. Dictionary offers those that both chosen models write.
import Cocoa

let englishCode = "en"

/// As NAMES in languages.py.
let languageNames: [String: String] = [
    "ar": "Arabic", "bg": "Bulgarian", "cs": "Czech", "da": "Danish", "de": "German", "el": "Greek", "en": "English",
    "es": "Spanish", "et": "Estonian", "fi": "Finnish", "fr": "French", "hr": "Croatian", "hu": "Hungarian",
    "it": "Italian", "ja": "Japanese", "ko": "Korean", "lt": "Lithuanian", "lv": "Latvian", "mt": "Maltese",
    "nl": "Dutch", "pl": "Polish", "pt": "Portuguese", "ro": "Romanian", "ru": "Russian", "sk": "Slovak",
    "sl": "Slovenian", "sv": "Swedish", "uk": "Ukrainian", "vi": "Vietnamese", "zh": "Chinese",
]

func languageName(_ code: String) -> String { languageNames[code] ?? "“\(code)”" }

/// "fr", "FR-CA" and "French" are all fr. What is no language stays as it was written.
func languageCode(_ said: String) -> String {
    let low = said.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”.").union(.whitespaces)).lowercased()
    if let code = languageNames.first(where: { $0.value.lowercased() == low })?.key { return code }
    let short = String(low.prefix { $0 != "-" && $0 != "_" })
    return languageNames[short] == nil ? low : short
}

// MARK: a class's word list

private func isLanguageLine(_ line: String) -> Bool {
    line.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("@language:")
}

/// The language that a word list names.
func vocabLanguage(_ text: String) -> String {
    guard let line = listLines(text).map({ String($0) }).first(where: isLanguageLine), let colon = line.firstIndex(of: ":") else { return englishCode }
    let code = languageCode(String(line[line.index(after: colon)...]))
    return code.isEmpty ? englishCode : code
}

/// The same word list in this language. For English the line goes, so that the list is as it was before there was one.
func vocabText(_ text: String, language: String) -> String {
    var lines = (text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text).components(separatedBy: "\n")
    let at = lines.firstIndex(where: isLanguageLine)
    lines.removeAll(where: isLanguageLine)
    if language != englishCode {
        // Under the comment at the top, which says what the file is.
        lines.insert("@language: \(language)", at: at ?? lines.firstIndex { !$0.hasPrefix("#") } ?? lines.count)
    }
    return lines.joined(separator: "\n")
}

func classLanguage(_ name: String) -> String {
    vocabLanguage((try? String(contentsOf: classVocabURL(name), encoding: .utf8)) ?? "")
}

func setClassLanguage(_ name: String, _ language: String) throws {
    let file = classVocabURL(name)
    try FileManager.default.createDirectory(at: vocabDir, withIntermediateDirectories: true)
    // One that is there and can't be read is left alone: writing it would lose its words.
    let text = FileManager.default.fileExists(atPath: file.path) ? try String(contentsOf: file, encoding: .utf8) : "# \(name). One term on each line.\n"
    try vocabText(text, language: language).write(to: file, atomically: true, encoding: .utf8)
}

// MARK: what the chosen models write

struct ModelLanguages: Equatable {
    var draft: Set<String>
    /// Nil where no accurate model has a say: the pass is off, or a cloud client does it.
    var accurate: Set<String>?
    var draftName = "The draft model"
    var accurateName = "The accurate model"

    /// Both write these.
    var offered: Set<String> { accurate.map { draft.intersection($0).union([englishCode]) } ?? draft }

    /// What a class in this language has to expect from the chosen models, or nothing.
    func warning(_ language: String) -> String {
        let name = languageName(language)
        if language == englishCode { return "" }
        if !draft.contains(language) {
            return "\(draftName) does not know \(name), so recordings of this class wait in the Inbox. Choose another draft model in Settings → Models."
        }
        if let accurate, !accurate.contains(language) {
            return "\(accurateName) does not know \(name), so the fast draft is the transcript. Settings → Models has accurate models that do."
        }
        return ""
    }
}

extension ModelCatalog {
    func languages(of option: ModelOption?) -> Set<String> {
        Set(option?.languages.flatMap { languages?[$0] } ?? [englishCode])
    }
}

func chosenModelLanguages() -> ModelLanguages {
    let every = Set(languageNames.keys)
    guard let catalog = loadModelCatalog() else { return .init(draft: [englishCode], accurate: nil) }
    let choice = savedModelChoice(), cloud = loadCloudStore()
    let draft = catalog.fast.first { $0.id == choice?.fast ?? catalog.defaultFast }
    let accurate = choice?.accurate ?? catalog.defaultAccurate
    let night = catalog.accurate.first { $0.id == accurate }
    let drafter = cloudClient(id: cloud.draft), clientFinishes = cloudClient(id: cloud.accurate) != nil
    return .init(draft: drafter.map { isLecternCloud($0) ? lecternCloudLanguages : every } ?? catalog.languages(of: draft),
                 accurate: clientFinishes || accurate == "off" ? nil : catalog.languages(of: night),
                 draftName: drafter?.name ?? draft?.name ?? "The draft model", accurateName: night?.name ?? "The accurate model")
}

/// What is not done in a class in another language, because it was made for English.
let leftOutNote = "Left out, because Lectern only does it in English: keeping just the questions of students, spoken maths as formulas, and which slide a paragraph belongs to."

/// `--selftest-languages <out>`: the word lists' line, the words of a paragraph, and what each pair of models offers.
func selftestLanguages(_ out: URL) {
    var lines: [String] = []
    for said in ["fr", "FR-ca", " French ", "zh_Hans", "Klingon"] { lines.append("code \(said): \(languageCode(said))") }
    let list = "# Calculus.\n@match: Calc\n\nlimit\n"
    let french = vocabText(list, language: "fr")
    lines.append("french: \(french.replacingOccurrences(of: "\n", with: "|"))")
    lines.append("read: \(vocabLanguage(french)) \(vocabLanguage(list)) \(vocabLanguage("@Language: Japanese\n"))")
    lines.append("changed: \(vocabText(french, language: "de").replacingOccurrences(of: "\n", with: "|"))")
    lines.append("english again: \(vocabText(french, language: "en") == list)")
    let said = "[unclear] 今日は、deep learning の API」を。A"
    lines.append("japanese: \(spokenWords(said, "ja").joined(separator: "|"))")
    lines.append("english: \(spokenWords("so 今日 it is", "en").joined(separator: "|"))")
    let turn = TranscriptTurn(speaker: "A", start: 0, end: 4, text: "今日は、deep", words: [.init(text: "今", start: 0, end: 1), .init(text: "日", start: 1, end: 2),
        .init(text: "は、", start: 2, end: 3), .init(text: "deep", start: 3, end: 4)], language: "ja")
    lines.append("times: \(timedWords(turn).map { "\($0.text)@\(Int($0.start))" }.joined(separator: " "))")
    if let catalog = loadModelCatalog() {
        for fast in catalog.fast {
            for night in catalog.accurate {
                let both = ModelLanguages(draft: catalog.languages(of: fast), accurate: night.id == "off" ? nil : catalog.languages(of: night))
                lines.append("\(fast.id) + \(night.id): \(both.offered.count) \(both.offered.sorted().joined(separator: " "))")
            }
        }
    }
    try? lines.joined(separator: "\n").write(to: out, atomically: true, encoding: .utf8)
}

// MARK: words without spaces

private let spacelessLetter = "\\u3005-\\u3007\\u3040-\\u30ff\\u31f0-\\u31ff\\u3400-\\u4dbf\\u4e00-\\u9fff\\uf900-\\ufaff\\uff66-\\uff9f\\U00020000-\\U0003ffff"
private let spacelessMark = "\\u3001-\\u3003\\u3008-\\u301f\\u30fb\\uff01-\\uff0f\\uff1a-\\uff20\\uff3b-\\uff40\\uff5b-\\uff65"
private let spacelessOpens = "\\u3008\\u300a\\u300c\\u300e\\u3010\\u3014\\u3016\\uff08\\uff3b\\uff5b\\uff62"
/// _PIECE in languages.py: one letter with the marks around it, or a word in Latin letters, or marks alone.
private let spacelessPiece = try! NSRegularExpression(
    pattern: "[\(spacelessOpens)]*[\(spacelessLetter)](?:[^\\S\\n]*(?![\(spacelessOpens)])[\(spacelessMark)…])*|[^\\s\(spacelessLetter)]+")

func writesWithoutSpaces(_ language: String) -> Bool { language == "ja" || language == "zh" }

func spacelessRanges(_ text: String) -> [NSRange] {
    spacelessPiece.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)).map(\.range)
}

/// The words of a text, as split() in languages.py has them. The word times in the JSON count them like this.
func spokenWords(_ text: String, _ language: String) -> [String] {
    guard writesWithoutSpaces(language) else { return text.split(whereSeparator: \.isWhitespace).map(String.init) }
    let whole = text as NSString
    return spacelessRanges(text).map { whole.substring(with: $0).filter { !$0.isWhitespace } }
}

/// Words as a text, as join() in languages.py does it.
func joinedWords(_ words: [String], _ language: String) -> String {
    guard writesWithoutSpaces(language) else { return words.joined(separator: " ") }
    // Letters and marks of theirs, without the wide forms of ours.
    let theirs: [ClosedRange<UInt32>] = [0x3001...0x30FF, 0x31F0...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF01...0xFF0F,
                                         0xFF1A...0xFF20, 0xFF3B...0xFF40, 0xFF5B...0xFF9F, 0x20000...0x3FFFF]
    func full(_ c: Character?) -> Bool { c?.unicodeScalars.first.map { v in theirs.contains { $0.contains(v.value) } } ?? false }
    return words.reduce("") { text, word in text.isEmpty || full(text.last) || full(word.first) ? text + word : "\(text) \(word)" }
}

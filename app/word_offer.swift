// After a correction: does the changed word belong in the class's word list, and what exactly would be written there?
// A term with the way it was misheard behind it ("Fourier: fury a") is put right in every later lecture of the class,
// wherever those words are said. So an ordinary word is never offered as a mishearing, and nothing is written without a click.
// Vocab/<Class>.txt is read by the pipeline (build_vocab and apply_aliases in transcribe_meetings.py).
import Cocoa

/// What a correction could add to a class's word list.
struct WordOffer: Equatable {
    let cls: String
    let term: String
    let heard: String
    /// The line with the mishearing, and the one without. Nil when it is not offered.
    var both: String?
    var termOnly: String?
    /// The line that is in the list now and gets the mishearing behind it.
    var replaces: String?
    /// Why the mishearing is left out, or what to think of before it goes in.
    var note = ""
}

/// Words too common to be put right by a list, also as a pair: "of the".
private let everydayWords = Set("""
a about above after again all also am an and any are as at be because been before being below between both but by can could did do does \
doing down during each few for from further get go good had has have having he her here hers him his how i if in into is it its just let \
like look make many may me more most much my no nor not now of off on once one only or other our out over own quite really right said \
same say see she should so some such take than that the their them then there these they thing this those through to too two under until \
up us use very want was way we well were what when where which while who why will with would yes yet you your okay ok yeah um uh
""".split(whereSeparator: \.isWhitespace).map(String.init))

/// Words the dictionary of macOS is too old for.
private let newerWords: Set<String> = ["online", "offline", "website", "email", "internet", "software", "laptop", "app", "okay", "ok", "smartphone",
                                       "download", "upload", "workflow", "feedback", "database", "teamwork", "lifestyle", "startup", "blog", "podcast"]

/// The words of /usr/share/dict/words that are not names. Read once, when the first correction is saved.
private let dictionaryWords = dictionary.words
private let dictionaryNames = dictionary.names   // French, Monday; in lower case
private let dictionary: (words: Set<String>, names: Set<String>) = {
    let lines = (try? String(contentsOfFile: "/usr/share/dict/words", encoding: .utf8))?.split(separator: "\n") ?? []
    let isWord = { (line: Substring) -> Bool in line.utf8.first.map { $0 >= 0x61 } ?? false }
    return (Set(lines.lazy.filter(isWord).map(String.init)), Set(lines.lazy.filter { !isWord($0) }.map { $0.lowercased() }))
}()

func readDictionary() { _ = dictionaryWords.count }

/// Whether people say this word outside the course too. Unknown is the safe answer only for a word no dictionary has.
func isOrdinaryWord(_ raw: String) -> Bool {
    let word = raw.lowercased().replacingOccurrences(of: "’", with: "'").split(separator: "'").first.map(String.init) ?? ""
    if word.isEmpty || word.allSatisfy(\.isNumber) || dictionaryWords.isEmpty { return true }
    if everydayWords.contains(word) || newerWords.contains(word) || dictionaryWords.contains(word) { return true }
    for (end, instead) in [("ies", "y"), ("es", ""), ("s", ""), ("ied", "y"), ("ed", ""), ("ed", "e"), ("ing", ""), ("ing", "e")]
    where word.count > end.count + 2 && word.hasSuffix(end) {
        let stem = String(word.dropLast(end.count)) + instead
        if dictionaryWords.contains(stem) || newerWords.contains(stem) { return true }
        if let last = stem.last, stem.dropLast().last == last, dictionaryWords.contains(String(stem.dropLast())) { return true }   // planned, running
    }
    // A lecture in another language: the languages this Mac is set to. The dictionary above is English.
    let languages = Locale.preferredLanguages.prefix(3).map { String($0.prefix(2)) }.filter { $0 != "en" }
    return languages.contains { language in
        guard NSSpellChecker.shared.availableLanguages.contains(where: { $0.hasPrefix(language) }) else { return false }
        return [word, word.capitalized].contains {
            NSSpellChecker.shared.checkSpelling(of: $0, startingAt: 0, language: language, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).length == 0
        }
    }
}

/// Whether a word that was heard may have been right somewhere else in the course. Stricter than isOrdinaryWord, which also
/// judges the term, and a term can be a name: here French, Monday, feet and doesn't are ordinary too, and any word that the
/// spelling dictionary of the Mac has.
func canBeRight(_ raw: String) -> Bool {
    let word = raw.lowercased().replacingOccurrences(of: "’", with: "'")
    if isOrdinaryWord(word) || dictionaryNames.contains(word) || word.contains("'") && !word.hasSuffix("'s") { return true }
    return [word, word.capitalized].contains {
        NSSpellChecker.shared.checkSpelling(of: $0, startingAt: 0, language: "en", wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).length == 0
    }
}

/// The word without what stands around it: “Fourier's,” is Fourier.
private func bareWord(_ word: String) -> String {
    let core = word.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    for end in ["'s", "’s"] where core.hasSuffix(end) { return String(core.dropLast(2)) }
    return core
}

/// The places where a text was changed: what stood there, and what does now.
func wordChanges(from old: String, to new: String) -> [(heard: [String], said: [String])] {
    func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init).filter { $0 != "[unclear]" }.map(bareWord).filter { !$0.isEmpty }
    }
    let a = words(old), b = words(new)
    var gone = Set<Int>(), added = Set<Int>()
    for change in b.map({ $0.lowercased() }).difference(from: a.map { $0.lowercased() }) {
        switch change {
        case .remove(let i, _, _): gone.insert(i)
        case .insert(let i, _, _): added.insert(i)
        }
    }
    var out: [(heard: [String], said: [String])] = [], i = 0, j = 0
    while i < a.count || j < b.count {
        var heard: [String] = [], said: [String] = []
        while gone.contains(i) || added.contains(j) {
            if gone.contains(i) { heard.append(a[i]); i += 1 } else { said.append(b[j]); j += 1 }
        }
        if !heard.isEmpty || !said.isEmpty { out.append((heard, said)) }
        i += 1; j += 1
    }
    return out
}

/// How much two spellings have in common, from 0 to 1. A mishearing sounds like the word, and mostly looks like it. Another wording does not.
func alikeness(_ a: String, _ b: String) -> Double {
    let x = a.lowercased().filter(\.isLetter).map { $0 }, y = b.lowercased().filter(\.isLetter).map { $0 }
    guard !x.isEmpty, !y.isEmpty else { return 0 }
    var row = [Int](repeating: 0, count: y.count + 1)
    for c in x {
        var corner = 0
        for (j, d) in y.enumerated() {
            let above = row[j + 1]
            row[j + 1] = c == d ? corner + 1 : max(above, row[j])
            corner = above
        }
    }
    return 2 * Double(row[y.count]) / Double(x.count + y.count)
}

/// Whether these words are in the text, one after the other, in capitals or not.
private func has(_ text: String, _ words: String) -> Bool {
    func plain(_ text: String) -> String { " " + text.split(whereSeparator: \.isWhitespace).map { bareWord(String($0)).lowercased() }.joined(separator: " ") + " " }
    return plain(text).contains(plain(words))
}

/// What this correction could add to the class's word list, one offer for each changed term. None for a sentence that was
/// written anew, for a small fix, and for what the list has already. `list` is the text of the class's file, `common` that of
/// _common.txt, and `others` the terms of the other classes, in lower case.
func wordOffers(from old: String, to new: String, cls: String, list: String, common: String, others: Set<String>) -> [WordOffer] {
    guard !cls.isEmpty else { return [] }
    let changes = wordChanges(from: old, to: new)
    var pairs: [(heard: String, term: String)] = []
    for change in changes {
        let pair = (heard: change.heard.joined(separator: " "), term: change.said.joined(separator: " "))
        if !pairs.contains(where: { $0.heard.lowercased() == pair.heard.lowercased() && $0.term.lowercased() == pair.term.lowercased() }) { pairs.append(pair) }
    }
    guard pairs.count <= 3 else { return [] }   // that is another sentence, and no misheard term
    let own = parseVocabTerms(list), shared = parseVocabTerms(common)
    let known = Set((own + shared).map { $0.term.lowercased() })

    return pairs.compactMap { heard, term in
        let heardWords = heard.split(separator: " ").map(String.init), termWords = term.split(separator: " ").map(String.init)
        guard (1...4).contains(heardWords.count), (1...3).contains(termWords.count), term.filter(\.isLetter).count >= 3,
              !(heard + term).contains(where: { ",:#@".contains($0) }), alikeness(heard, term) >= 0.5 else { return nil }
        let (h, t) = (heard.lowercased(), term.lowercased())
        // The same word in another form: "kilonewton" would turn every "kilonewtons" into it.
        if [("s", ""), ("es", ""), ("ed", ""), ("ing", ""), ("", "")].contains(where: { h + $0.0 == t || t + $0.0 == h }) { return nil }
        let heardIsOrdinary = heardWords.allSatisfy(canBeRight)
        if heardIsOrdinary, termWords.allSatisfy(isOrdinaryWord) { return nil }   // "their" for "there": no list can tell them apart
        // The list puts this right already, alone or as part of a longer line: "squeeze theorem: squeeze thm".
        if (own + shared).contains(where: { row in
            has(new, row.term) && has(row.term, term) && row.aliases.contains { has($0, heard) && has(old, $0) } || row.aliases.contains { $0.lowercased() == h }
        }) { return nil }

        var offer = WordOffer(cls: cls, term: term, heard: heard)
        let row = own.first { $0.term.lowercased() == t }
        if row == nil, !known.contains(t) { offer.termOnly = term }
        let inLater = "in later \(cls) lectures"
        if known.contains(h) {
            offer.note = "“\(heard)” is a term in the word list itself, so it stays as it is \(inLater)."
        } else if heardIsOrdinary, heardWords.count == 1 || heardWords.allSatisfy({ everydayWords.contains($0.lowercased()) }) {
            offer.note = heardWords.count == 1 ? "“\(heard)” is an ordinary word, so Lectern does not replace it \(inLater)."
                : "“\(heard)” is said all the time, so Lectern does not replace it \(inLater)."
        } else if h.filter(\.isLetter).count < 3 {
            offer.note = "“\(heard)” is too short to replace it \(inLater)."
        } else {
            offer.both = row.map { $0.line + ($0.aliases.isEmpty ? $0.line.hasSuffix(":") ? " " : ": " : ", ") + heard } ?? "\(term): \(heard)"
            offer.replaces = row?.line
            offer.note = heardIsOrdinary ? "Careful: “\(heard)” is made of ordinary words. Every “\(heard)” \(inLater) becomes “\(row?.term ?? term)”, also where it was right."
                : "Every “\(heard)” \(inLater) becomes “\(row?.term ?? term)”. Lectures you already have stay as they are."
        }
        if offer.both == nil { offer.note += " By itself the word helps Lectern recognise \(cls) lectures, and some speech models listen for it." }
        if offer.termOnly != nil, others.contains(t) { offer.note += " Another class lists “\(term)” too, so it says less about which class a recording is from." }
        return offer.both == nil && offer.termOnly == nil ? nil : offer
    }
}

/// The offers for a lecture of this class, from the files on this Mac. A list that can't be read gets none.
func wordOffers(from old: String, to new: String, cls: String) -> [WordOffer] {
    let file = classVocabURL(cls)
    func read(_ url: URL) -> String? {
        FileManager.default.fileExists(atPath: url.path) ? listText(url)?.text : ""
    }
    guard !cls.isEmpty, !wordChanges(from: old, to: new).isEmpty, let list = read(file) else { return [] }
    return wordOffers(from: old, to: new, cls: cls, list: list, common: read(vocabDir.appendingPathComponent("_common.txt")) ?? "",
                      others: otherClassTermKeys(cls))
}

/// A word list as it is on the disk, and how it is written there.
private func listText(_ url: URL) -> (text: String, encoding: String.Encoding)? {
    var encoding = String.Encoding.utf8
    if let text = try? String(contentsOf: url, encoding: .utf8) { return (text, .utf8) }
    return (try? String(contentsOf: url, usedEncoding: &encoding)).map { ($0, encoding) }
}

/// What a click on Add did, so that it can be taken back.
struct WordListChange {
    let file: URL
    let before: String?
    let after: String
    let line: String
}

/// Write this line into the class's word list: in the place of `replacing`, or at its end. Everything else in the file stays.
func addToWordList(_ cls: String, line: String, replacing: String?) throws -> WordListChange {
    struct Unreadable: LocalizedError { let name: String; var errorDescription: String? { "\(name) can't be read, so nothing was added." } }
    struct Moved: LocalizedError { let line: String; var errorDescription: String? { "The line “\(line)” is not in the word list any more, so nothing was added." } }
    let file = classVocabURL(cls)
    try FileManager.default.createDirectory(at: vocabDir, withIntermediateDirectories: true)
    guard FileManager.default.fileExists(atPath: file.path) else {
        let text = line + "\n"
        try text.write(to: file, atomically: true, encoding: .utf8)
        return WordListChange(file: file, before: nil, after: text, line: line)
    }
    guard let (before, encoding) = listText(file) else { throw Unreadable(name: file.lastPathComponent) }
    var after = before
    if let replacing {
        // The line itself, with whatever spaces it stands in.
        var at: Range<String.Index>?
        before.enumerateSubstrings(in: before.startIndex..., options: .byLines) { text, range, _, stop in
            guard let text, text.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\u{FEFF}"))) == replacing else { return }
            at = before.range(of: replacing, range: range)
            stop = true
        }
        guard let at else { throw Moved(line: replacing) }
        after.replaceSubrange(at, with: line)
    } else {
        let end = before.contains("\r\n") ? "\r\n" : "\n"
        if let last = after.last, !last.isNewline { after += end }
        // What follows a "# from: syllabus" counts as found there. This was added by hand.
        if let marked = parseVocabTerms(before).last?.marked, marked != .hand { after += sourceComment(.hand) + end }
        after += line + end
    }
    try after.write(to: file, atomically: true, encoding: encoding)
    return WordListChange(file: file, before: before, after: after, line: line)
}

/// Take that back. False when somebody has changed the list since.
func undoWordList(_ change: WordListChange) -> Bool {
    guard let (now, encoding) = listText(change.file), now == change.after else { return false }
    guard let before = change.before else { return (try? FileManager.default.removeItem(at: change.file)) != nil }
    return (try? before.write(to: change.file, atomically: true, encoding: encoding)) != nil
}

/// `--selftest-word-offer <cases.json> <out.json>`: [[heard text, corrected text, class]] → what each offers. With a fourth
/// value, "both" or "term", that button is pressed, and with "undo" after it, taken back.
func selftestWordOffer(_ cases: URL, _ out: URL) {
    let rows = (try? JSONSerialization.jsonObject(with: Data(contentsOf: cases))) as? [[String]] ?? []
    let answers: [[[String: String]]] = rows.map { row in
        let offers = wordOffers(from: row[0], to: row[1], cls: row[2])
        if row.count > 3, let offer = offers.first, let line = row[3] == "both" ? offer.both : offer.termOnly {
            do {
                let change = try addToWordList(offer.cls, line: line, replacing: row[3] == "both" ? offer.replaces : nil)
                if row.count > 4 { _ = undoWordList(change) }
            } catch { return [["error": error.localizedDescription]] }
        }
        return offers.map { offer in
            var said = ["note": offer.note]
            said["both"] = offer.both
            said["term"] = offer.termOnly
            said["replaces"] = offer.replaces
            return said
        }
    }
    try? JSONSerialization.data(withJSONObject: answers, options: [.prettyPrinted, .sortedKeys]).write(to: out)
}

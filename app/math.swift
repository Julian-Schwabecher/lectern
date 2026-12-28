// Spoken maths → LaTeX, and LaTeX → readable notation for the Lectures preview.
// The pipeline stores the same LaTeX in each transcript JSON (`math`, `math_spans`). Its rules, and why a formula
// is left in words where it could be read in two ways, are in math_latex.py. Change both together.
// Lectures renders that notation; it never shows the dollar signs.
import Cocoa

struct MathSpan {
    let from: Int
    let to: Int
    let latex: String
}

struct SpokenMath {
    let text: String
    let spans: [MathSpan]
}

private let mathEnglishLetters: Set<String> = ["a", "i"]
/// What follows "a" or "i" when it is a variable: "b times a is", not "three times a week".
private let mathAfterA: Set<String> = [
    "all", "and", "are", "as", "at", "because", "becomes", "but", "by", "cubed", "divided", "equal",
    "equals", "for", "from", "gives", "goes", "greater", "here", "if", "in", "is", "less", "minus", "of",
    "ok", "okay", "on", "or", "over", "plus", "raised", "right", "so", "squared", "that", "then", "times",
    "to", "was", "we", "when", "where", "which", "will", "with", "would",
]
private let mathAfterI: Set<String> = [
    "all", "and", "cubed", "divided", "equal", "equals", "from", "goes", "greater", "is", "less", "minus",
    "or", "over", "plus", "raised", "squared", "times", "to",
]
private let mathAfterCapitalI: Set<String> = ["cubed", "divided", "equals", "is", "minus", "over", "plus", "raised", "squared", "times"]
private let mathDeterminerNouns: Set<String> = [
    "function", "functions", "number", "numbers", "product", "lot", "bit",
    "few", "couple", "limit", "rule", "proof", "graph", "line", "lines",
    "point", "constant", "variable", "factor", "term", "root", "roots",
    "power", "fraction", "minute", "second", "hour", "day", "off", "away",
]
/// The formulas in a transcript are shown as they are from this version of the converter on (KEPT_VERSION in math_latex.py).
let spokenMathVersion = 2
private let mathGreek: [String: String] = [
    "alpha": "\\alpha", "beta": "\\beta", "gamma": "\\gamma", "delta": "\\delta",
    "epsilon": "\\epsilon", "theta": "\\theta", "lambda": "\\lambda", "mu": "\\mu",
    "pi": "\\pi", "sigma": "\\sigma", "phi": "\\phi", "psi": "\\psi", "omega": "\\omega",
    "rho": "\\rho", "tau": "\\tau", "eta": "\\eta", "kappa": "\\kappa", "nu": "\\nu",
]
private let mathFuncs: [String: String] = [
    "sine": "\\sin", "sin": "\\sin", "cosine": "\\cos", "cos": "\\cos",
    "tangent": "\\tan", "tan": "\\tan", "secant": "\\sec", "sec": "\\sec",
    "cosecant": "\\csc", "csc": "\\csc", "cotangent": "\\cot", "cot": "\\cot",
    "arcsin": "\\arcsin", "arccos": "\\arccos", "arctan": "\\arctan",
    "log": "\\log", "ln": "\\ln", "exp": "\\exp",
]
private let mathFuncsNeedOf: Set<String> = ["cosecant", "cot", "cotangent", "csc", "sec", "secant", "tan", "tangent"]
private let mathOrdinals: [String: String] = [
    "first": "1", "second": "2", "third": "3", "fourth": "4", "fifth": "5",
    "sixth": "6", "seventh": "7", "eighth": "8", "ninth": "9", "tenth": "10",
]
private let mathNumberWords: [String: String] = [
    "zero": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5",
    "six": "6", "seven": "7", "eight": "8", "nine": "9", "ten": "10",
    "eleven": "11", "twelve": "12",
]
private let mathFractions = mathOrdinals.filter { !["first", "second"].contains($0.key) }.merging(["half": "2", "quarter": "4"]) { a, _ in a }
/// A number before one of these is only the start of a number: "two hundred", "five point three", "two thirds".
private let mathNumberGoesOn: Set<String> = [
    "billion", "dozen", "eighth", "eighths", "fifth", "fifths", "fourth", "fourths", "half", "halves",
    "hundred", "hundredths", "million", "ninth", "ninths", "point", "quarter", "quarters", "seventh",
    "sevenths", "sixth", "sixths", "tenth", "tenths", "third", "thirds", "thousand", "trillion",
]
/// ... and one after these is only the end of it: "twenty five".
private let mathNumberBefore: Set<String> = [
    "billion", "eighteen", "eighty", "fifteen", "fifty", "forty", "fourteen", "hundred", "million",
    "nineteen", "ninety", "point", "seventeen", "seventy", "sixteen", "sixty", "thirteen", "thirty",
    "thousand", "trillion", "twenty",
]
/// A mark on the letter before it, which has no notation here: "x sub one", "f prime of x".
private let mathLetterMarks: Set<String> = ["bar", "dot", "hat", "inverse", "naught", "nought", "prime", "star", "sub", "subscript", "tilde"]
/// The letter or number after these is a name: "vitamin c", "section b at 3", "chapter 4 over the break".
private let mathLabels: Set<String> = [
    "appendix", "block", "building", "chapter", "chapters", "class", "day", "exercise", "exercises",
    "exhibit", "figure", "figures", "grade", "grades", "group", "groups", "hepatitis", "item", "items",
    "lab", "lecture", "lectures", "level", "option", "options", "page", "pages", "part", "parts", "phase",
    "plan", "plans", "problem", "problems", "question", "questions", "room", "rooms", "section", "sections",
    "slide", "slides", "stage", "step", "steps", "table", "tables", "team", "teams", "type", "types",
    "unit", "units", "version", "vitamin", "vitamins", "week", "weeks",
    "gate", "platform", "recitation", "seat", "seed", "session", "verse", "verses",
]
private let mathUnits: Set<String> = [
    "bucks", "day", "days", "degree", "degrees", "dollar", "dollars", "hour", "hours", "kilometers",
    "kilometres", "mile", "miles", "minute", "minutes", "month", "months", "page", "pages", "people",
    "percent", "point", "points", "second", "seconds", "semester", "semesters", "students", "times", "week",
    "weekend", "weekends", "weeks", "year", "years",
]
/// "Go from b to the second floor" has no power in it.
private let mathCounted: Set<String> = [
    "bucks", "case", "cases", "chapter", "class", "column", "day", "days", "degree", "degrees", "dollar",
    "dollars", "edition", "end", "example", "examples", "floor", "generation", "grade", "group", "half",
    "hour", "hours", "item", "kilometers", "kilometres", "lecture", "level", "line", "mile", "miles",
    "minute", "minutes", "month", "months", "one", "ones", "option", "other", "others", "page", "pages",
    "part", "party", "people", "percent", "period", "person", "place", "point", "points", "problem",
    "quarter", "question", "round", "row", "second", "seconds", "section", "semester", "semesters", "side",
    "slide", "stage", "step", "student", "students", "team", "thing", "things", "time", "times", "week",
    "weekend", "weekends", "weeks", "year", "years",
]
/// These name a formula that ends before the equals sign: "the derivative of x squared equals 2x".
private let mathMadeOf: Set<String> = [
    "antiderivative", "average", "conjugate", "cube", "curl", "degree", "derivative", "derivatives",
    "determinant", "dimension", "divergence", "expectation", "gradient", "integral", "inverse", "limit",
    "magnitude", "mean", "median", "modulus", "norm", "probability", "rank", "reciprocal", "square", "trace",
    "transpose", "variance",
]
/// The number after a month is a day: "from March 3 to the ninth".
private let mathMonths: Set<String> = [
    "april", "august", "december", "february", "january", "july", "june", "march", "may", "november",
    "october", "september",
]
/// The "to" after one of these is its own: "add y to the x axis", "go from b to the fourth".
private let mathToVerbs: Set<String> = [
    "add", "added", "adding", "adds", "applied", "apply", "attach", "attached", "change", "changed", "changes",
    "changing", "compare", "compared", "compares", "comparing", "connect", "connected", "connects", "from",
    "go", "goes", "going", "map", "mapped", "maps", "move", "moved", "moves", "moving", "relate", "relates",
    "send", "sends", "sent", "went",
]
/// "X to the y axis" is no power.
private let mathAxes: Set<String> = [
    "axes", "axis", "chord", "chromosome", "chromosomes", "component", "coordinate", "coordinates",
    "direction", "key", "node", "note", "plane", "position", "string", "vertex",
]
/// Pi is a kind of these, and the number before it counts them: "two pi bonds".
private let mathPiNouns: Set<String> = [
    "bond", "bonding", "bonds", "day", "days", "electron", "electrons", "meson", "mesons", "orbital",
    "orbitals", "system", "systems",
]
/// "P of A given B": what is inside the brackets goes on after the first letter.
private let mathEvents: Set<String> = [
    "e", "expectation", "p", "pr", "probability",
]
/// "I prefer x over y" divides nothing.
private let mathChoices: Set<String> = [
    "choose", "chooses", "chose", "chosen", "favor", "favors", "favour", "favours", "pick", "picked", "picks",
    "prefer", "preferred", "prefers",
]
/// A root of an equation, not of the number after it: "the root x".
private let mathOneRoot: Set<String> = [
    "a", "double", "each", "every", "first", "one", "other", "second", "that", "the", "third", "this",
]
private let mathSumWords: Set<String> = ["product", "sum", "summation"]
/// Greek letters that are plain words too: "the beta version", "delta airlines", "omega three".
private let mathGreekWords: Set<String> = ["alpha", "beta", "delta", "gamma", "omega", "pi", "sigma"]
/// Letters that stand for something without a formula around them, after a number (3x, not 5k) and before "of" and a number.
private let mathAfterNumber: Set<String> = ["h", "n", "r", "t", "u", "v", "w", "x", "y", "z"]
private let mathFunctionLetters: Set<String> = ["f", "g", "h", "p", "r", "s", "v", "x", "y"]
private let mathFunctionsAt: Set<String> = ["cos", "cosine", "f", "g", "h", "sin", "sine", "tangent"]
/// Put in a formula that can be read in two ways. It is never shown.
private let mathUnsure = "\0"
private let mathStop: Set<String> = [
    "the", "a", "an", "of", "and", "or", "to", "in", "on", "for", "with", "is",
    "are", "was", "were", "be", "this", "that", "it", "we", "you", "i", "as",
    "so", "if", "then", "than", "from", "by", "at", "its", "it's", "that's",
    "there's", "here", "there", "what", "which", "when", "where", "who",
    "because", "about", "into", "over", "under", "after", "before", "just",
    "also", "very", "really", "some", "any", "each", "every", "both", "all",
    "not", "no", "yes", "do", "does", "did", "can", "could", "would", "should",
    "will", "have", "has", "had", "been", "being", "our", "their", "my",
    "your", "his", "her", "them", "they", "he", "she", "but", "how", "why",
    "these", "those", "such", "same", "other", "another", "more", "most",
    "less", "least", "only", "even", "still", "already", "now", "well",
    "okay", "ok", "um", "uh", "like", "let", "let's", "lets", "going",
    "goes", "go", "get", "got", "make", "see", "look", "take", "say",
    "said", "says", "want", "need", "know", "think", "called", "what's",
]
/// What can follow a number that ends a formula. Any other word is what the number counts:
/// "log 3 entries", "4 over 3 seasons", "up to the fourth string".
private let mathGoesOn = mathStop.subtracting(["of", "after", "another", "other", "more", "most", "same", "such"]).union([
    "becomes", "cubed", "d", "divided", "dt", "dx", "dy", "equal", "equals", "evaluated", "factorial", "gives",
    "means", "minus", "over", "plus", "raised", "right", "squared", "term", "terms", "times",
])

/// Only these, a letter and a number matter to MathParser.spans as the next word. Nearly every word of a lecture is another one.
private let mathStarters: Set<String> = mathSumWords.union(mathGreek.keys).union(mathFuncs.keys).union(mathNumberWords.keys).union([
    "the", "minus", "negative", "square", "cube", "nth", "absolute", "limit", "quantity", "d", "dx", "dy", "root",
    "given", "and", "or", "intersect", "union",
])

private struct MathTok {
    let raw: String
    /// In small letters, to compare.
    let word: String
    /// As it is written.
    let said: String
    let punct: String
}

/// Cuts the text at white space, and the punctuation off the end of each word. Every word of every lecture comes
/// through here, so ASCII is scanned as bytes. A mark or another character can join the ASCII one beside it, so white
/// space only cuts here when both its neighbours are ASCII. What is between two cuts and not ASCII is read by character.
private func mathTokenize(_ text: String) -> [MathTok] {
    var text = text
    return text.withUTF8 { bytes in
        var toks: [MathTok] = []
        var from = 0, ascii = true
        for i in 0...bytes.count {
            if i < bytes.count {
                guard mathIsAsciiSpace(bytes[i]), i == 0 || bytes[i - 1] < 0x80, i + 1 == bytes.count || bytes[i + 1] < 0x80 else {
                    if bytes[i] >= 0x80 { ascii = false }
                    continue
                }
            }
            if from < i {
                let part = UnsafeBufferPointer(rebasing: bytes[from..<i])
                if ascii { toks.append(mathAsciiTok(part)) } else { toks += mathTokenizeByCharacter(String(decoding: part, as: UTF8.self)) }
            }
            from = i + 1
            ascii = true
        }
        return toks
    }
}

private func mathIsAsciiSpace(_ c: UInt8) -> Bool { c == 0x20 || (0x09...0x0D).contains(c) }

private func mathIsAsciiPunct(_ c: UInt8) -> Bool {
    switch Unicode.Scalar(c) {
    case ".", ",", ";", ":", "!", "?": true
    default: false
    }
}

/// One word in ASCII, without white space.
private func mathAsciiTok(_ part: UnsafeBufferPointer<UInt8>) -> MathTok {
    var end = part.count
    while end > 0, mathIsAsciiPunct(part[end - 1]) { end -= 1 }
    let raw = String(decoding: part, as: UTF8.self)
    let body = end == part.count ? raw : String(decoding: part[..<end], as: UTF8.self)
    let capitals = part.contains { (0x41...0x5A).contains($0) }
    return MathTok(raw: raw, word: capitals ? body.lowercased() : body, said: body, punct: String(decoding: part[end...], as: UTF8.self))
}

private func mathTokenizeByCharacter(_ text: String) -> [MathTok] {
    text.split(whereSeparator: \.isWhitespace).map { part in
        let raw = String(part)
        var body = raw
        var punct = ""
        while let last = body.last, ".,;:!?".contains(last) {
            punct = String(last) + punct
            body.removeLast()
        }
        return MathTok(raw: raw, word: body.lowercased(), said: body, punct: punct)
    }
}

private enum MathNumeral { case number, lettered }

/// "3" and "2.5" are a number, "3x" and "2.5t" are lettered, anything else is nil. Every word of every
/// lecture comes through here, so ASCII is scanned. A word that starts like a number and then has some other
/// character goes to the regular expressions, whose \d takes more than 0-9.
private func mathNumeral(_ w: String) -> MathNumeral? {
    var digits = 0, points = 0, lettered = false
    for c in w.unicodeScalars {
        if !c.isASCII {
            if w.range(of: #"^\d+(\.\d+)?$"#, options: .regularExpression) != nil { return .number }
            return w.range(of: #"^\d+(\.\d+)?[A-Za-z]$"#, options: .regularExpression) != nil ? .lettered : nil
        }
        if lettered { return nil }
        if ("0"..."9").contains(c) {
            digits += 1
        } else if digits == 0 {
            return nil
        } else if c == ".", points == 0 {
            points = 1
            digits = 0
        } else if mathIsAsciiLetter(c) {
            lettered = true
        } else {
            return nil
        }
    }
    return digits == 0 ? nil : lettered ? .lettered : .number
}

private func mathIsAsciiLetter(_ c: Unicode.Scalar) -> Bool {
    ("a"..."z").contains(c) || ("A"..."Z").contains(c)
}

private func mathIsLetter(_ w: String) -> Bool {
    guard let c = w.unicodeScalars.first, mathIsAsciiLetter(c) else { return false }
    return w.unicodeScalars.count == 1
}


private let mathRelops: [([String], String)] = [
    (["is", "less", "than", "or", "equal", "to"], "\\leq"),
    (["less", "than", "or", "equal", "to"], "\\leq"),
    (["is", "greater", "than", "or", "equal", "to"], "\\geq"),
    (["greater", "than", "or", "equal", "to"], "\\geq"),
    (["is", "equal", "to"], "="),
    (["equal", "to"], "="),
    (["equals"], "="),
    (["is", "less", "than"], "<"),
    (["less", "than"], "<"),
    (["is", "greater", "than"], ">"),
    (["greater", "than"], ">"),
]

private let mathDifferenceQuotient = try? NSRegularExpression(pattern: #"^(.*) ([+-]) \\frac\{(.+)\}\{(\\Delta [^}]+|\\Delta|h|dx)\}$"#)

private func mathIsPlainNumber(_ w: String) -> Bool { mathNumberWords[w] != nil || mathNumeral(w) == .number }

private func mathJoined(_ parts: [String], _ ops: [String]) -> String {
    zip(ops, parts.dropFirst()).reduce(parts[0]) { "\($0) \($1.0) \($1.1)" }
}

private func mathProduct(_ left: String, _ right: String) -> String {
    let tight = left.last?.isNumber == true && (right.first?.isLetter == true || right.hasPrefix("\\"))
    return tight ? left + right : "\(left) \(right)"
}

private func mathPower(_ base: String, _ exp: String) -> String {
    let script = exp.count == 1 ? exp : "{\(exp)}"
    let bare = base.count == 1 || (base.hasPrefix("(") && base.hasSuffix(")")) || mathNumeral(base) != nil
        || (base.hasPrefix("\\") && !base.contains("{") && !base.contains("("))
    return bare ? "\(base)^\(script)" : "(\(base))^\(script)"
}

/// Reads the words between two punctuation marks.
private final class MathParser {
    typealias Read = (latex: String, end: Int)
    let toks: [MathTok]
    /// What parseFactor found at each word. A minus is tried before it is read, so without this
    /// every one inside another doubles the work.
    private var factors: [Int: Read?] = [:]
    /// Something was said before the first word.
    let paused: Bool
    init(_ toks: [MathTok], paused: Bool = false) { self.toks = toks; self.paused = paused }
    var n: Int { toks.count }

    func word(_ i: Int) -> String { toks.indices.contains(i) ? toks[i].word : "" }
    func isLetter(_ i: Int) -> Bool { mathIsLetter(word(i)) }
    func isNumber(_ i: Int) -> Bool { mathIsPlainNumber(word(i)) }

    func matchWords(_ i: Int, _ words: String...) -> Bool { matchWords(i, words) != nil }

    func matchWords(_ i: Int, _ words: [String]) -> Int? {
        for (k, w) in words.enumerated() where word(i + k) != w { return nil }
        return i + words.count
    }

    func matchRelop(_ i: Int) -> (op: String, end: Int)? {
        for (words, op) in mathRelops {
            if let end = matchWords(i, words) { return (op, end) }
        }
        return nil
    }

    /// This letter stands for something. "a" can also be the article and "I" the speaker, "x" before a number can be
    /// a numbered variable, and one before "prime" or "sub" goes on.
    func isVariable(_ i: Int) -> Bool {
        guard isLetter(i), !isNumber(i + 1), !mathLetterMarks.contains(word(i + 1)) else { return false }
        if matchWords(i + 1, "double", "prime") || matchWords(i + 1, "plus", "plus") { return false }
        if !mathEnglishLetters.contains(word(i)) || i + 1 == n { return true }
        let after = word(i) == "a" ? mathAfterA : toks[i].said == "I" ? mathAfterCapitalI : mathAfterI
        let next = word(i + 1)
        return after.contains(next) || isLetter(i + 1) || mathNumeral(next) == .lettered || mathFuncs[next] != nil || mathGreek[next] != nil
    }

    /// The letter here goes on: "x one", "mu 0", "epsilon naught", "theta dot".
    func isMarked(_ i: Int) -> Bool { isNumber(i + 1) || mathLetterMarks.contains(word(i + 1)) }

    /// This number is said in one word. With fraction, "one fourth" may follow, which the caller reads.
    func isWholeNumber(_ i: Int, fraction: Bool = false) -> Bool {
        guard isNumber(i), !isNumber(i + 1) else { return false }
        let next = word(i + 1)
        if mathNumberGoesOn.contains(next), !(fraction && mathFractions[next] != nil) { return false }
        return !(next == "and" && ["a", "one"].contains(word(i + 2)) && mathFractions[word(i + 3)] != nil)
    }

    func startsFunction(_ i: Int) -> Bool {
        let w = word(i)
        if mathFuncs[w] != nil { return true }
        guard i + 2 < n, isLetter(i) || mathNumeral(w) == .lettered else { return false }
        return word(i + 1) == "of" || (word(i + 1) == "at" && mathFunctionsAt.contains(String(w.suffix(1))))
    }

    func takeDiv(_ j: Int) -> Int? {
        if word(j) == "over" { return j + 1 }
        if word(j) == "divided", word(j + 1) == "by" { return j + 2 }
        return nil
    }

    /// "All over two a": what is divided is everything before it.
    func takeWholeDiv(_ j: Int) -> Int? { matchWords(j, "all", "over") ? j + 2 : nil }

    func takeOp(_ j: Int) -> (op: String, end: Int)? {
        if matchWords(j, "plus", "or", "minus") { return ("\\pm", j + 3) }
        switch word(j) {
        case "plus": return ("+", j + 1)
        case "minus": return ("-", j + 1)
        default: return nil
        }
    }

    func parseDelta(_ i: Int) -> Read? {
        guard word(i) == "delta" else { return nil }
        if isVariable(i + 1) { return ("\\Delta \(toks[i + 1].said)", i + 2) }
        if isLetter(i + 1), !mathEnglishLetters.contains(word(i + 1)) { return nil }   // "delta x one"
        if isMarked(i) { return nil }
        return ("\\Delta", i + 1)
    }

    func parseAtom(_ i: Int, fraction: Bool = false) -> Read? {
        guard i < n else { return nil }
        let w = word(i)
        if w == "delta" { return parseDelta(i) }
        if isLetter(i) { return isVariable(i) ? (toks[i].said, i + 1) : nil }
        if isNumber(i) { return isWholeNumber(i, fraction: fraction) ? (mathNumberWords[w] ?? toks[i].said, i + 1) : nil }
        if mathNumeral(w) == .lettered { return (toks[i].said, i + 1) }
        if let g = mathGreek[w] { return isMarked(i) ? nil : (g, i + 1) }
        if let fn = mathFuncs[w], ["squared", "cubed"].contains(word(i + 1)) { return (fn, i + 1) }
        return nil
    }

    /// Exponent after 'to the power of' / 'raised to': n, 1/n, -1/4, m.
    func parseExponent(_ i: Int, named sure: Bool = false) -> Read? {
        var j = i
        var sign = ""
        if ["negative", "minus"].contains(word(j)) { sign = "-"; j += 1 }
        let left = parseAtom(j, fraction: true)
        // one over n, 1 over n
        if let left, word(left.end) == "over", let right = parseAtom(left.end + 1) {
            // "x to the n over n factorial", "e to the minus E over k T": where the exponent ends is not said.
            let sure = !sign.isEmpty || ["power", "of"].contains(word(i - 1)) || left.latex == "1" || (isNumber(j) && isNumber(left.end + 1))
            let more = !sure || joinsProduct(right.end) || word(right.end) == "factorial"
            return ("\(sign)\\frac{\(left.latex)}{\(right.latex)}" + (more ? mathUnsure : ""), right.end)
        }
        // "one fourth" / "negative one fourth"
        if let left, isNumber(j), let den = mathFractions[word(left.end)] {
            return ("\(sign)\\frac{\(left.latex)}{\(den)}", left.end + 1)
        }
        var named = sure || ["power", "of"].contains(word(i - 1))
        if mathOrdinals[word(j)] != nil || isNumber(j) {   // "x to the fourth", "two to the ten"
            guard let exp = mathOrdinals[word(j)] ?? left?.latex else { return nil }
            var k = j + 1
            if mathOrdinals[word(j)] != nil, word(k) == "power" { named = true; k += 1 }
            if !named, !endsExponent(k) || (exp == "1" && sign.isEmpty) { return nil }
            return (sign + exp, k)
        }
        if let left, named || !(mathAxes.contains(word(left.end)) || isCounted(left.end)) { return (sign + left.latex, left.end) }
        return nil
    }

    /// "To the second floor", "to the ten times a week", but not "to the ten times x".
    func isCounted(_ k: Int) -> Bool { mathCounted.contains(word(k)) && !(word(k) == "times" && parseFactor(k + 1) != nil) }

    /// The number before this word can be an exponent, and is not a place or a count: "to the fourth string".
    func endsExponent(_ k: Int) -> Bool {
        let w = word(k)
        if isCounted(k) { return false }
        return k >= n || mathGoesOn.contains(w) || mathGreek[w] != nil || mathFuncs[w] != nil || isLetter(k) || mathNumeral(w) == .lettered
    }

    /// The "to" at j is not a power of what began at start: "from March 3 to the ninth".
    func goesTo(_ start: Int, _ j: Int) -> Bool {
        let prev = word(start - 1), before = word(start - 2)
        if mathToVerbs.contains(prev) || mathToVerbs.contains(before) { return true }
        if isNumber(start), mathMonths.contains(prev) || mathLabels.contains(prev) { return true }
        // "from the n equals 3 to the n equals 2 level"
        return prev == "equals" && before == word(j + 2) && matchRelop(j + 3) != nil
    }

    /// One letter that nothing belongs to: the y of "e to the x plus y", not of "x to the n plus y to the n".
    func endsAlone(_ k: Int) -> Bool {
        isLetter(k) && word(k) != "c" && !canJuxtapose(k + 1) && !["to", "raised", "squared", "cubed", "times", "of", "at"].contains(word(k + 1))
    }

    func applyPowers(_ latex0: String, _ j0: Int, from start: Int) -> Read {
        var latex = latex0
        var j = j0
        while j < n {
            let w = word(j)
            if w == "squared" {
                // "a squared product" is English
                if mathDeterminerNouns.contains(word(j + 1)) { break }
                latex = mathPower(latex, "2"); j += 1; continue
            }
            if w == "cubed" { latex = mathPower(latex, "3"); j += 1; continue }
            var expAt: Int?
            if w == "to", word(j + 1) == "the" {
                var k = j + 2
                if word(k) == "power" { k += 1; if word(k) == "of" { k += 1 } }
                expAt = k == j + 2 && goesTo(start, j) ? nil : k
            } else if w == "raised", word(j + 1) == "to" {
                var k = j + 2
                if word(k) == "the" { k += 1 }
                if word(k) == "power" { k += 1; if word(k) == "of" { k += 1 } }
                expAt = k
            }
            guard let expAt, var exp = parseExponent(expAt, named: latex == "10" && word(start - 1) == "times") else { break }   // 10 is sure in "6 times 10 to the 23 atoms"
            let natural = latex == "e"
            if natural { exp = withFactors(exp) }   // "e to the i pi", "e to the minus r t"
            j = exp.end
            // "x to the n minus one" has the one in the exponent, "e to the x plus c" does not.
            var more = joinsProduct(j) || ["squared", "cubed"].contains(word(j)) || (natural && takeDiv(j) != nil)
            if isLetter(j - 1), let op = takeOp(j), isNumber(j + 1) || endsAlone(op.end) { more = true }
            latex = mathPower(latex, exp.latex) + (more ? mathUnsure : "")
        }
        return (latex, j)
    }

    /// The root sign and where the words under it begin.
    func rootStarts(_ i: Int) -> (sign: String, at: Int)? {
        let j = word(i) == "the" ? i + 1 : i
        let sign: String
        var k = j + 2
        if word(j) == "square", ["root", "roots"].contains(word(j + 1)) {
            // plural "square roots" with no argument stays English
            if word(j + 1) == "roots", word(j + 2) != "of" { return nil }
            sign = "\\sqrt"
        } else if matchWords(j, "cube", "root") {
            sign = "\\sqrt[3]"
        } else if matchWords(j, "nth", "root") {
            sign = "\\sqrt[n]"
        } else if matchWords(j, "n", "th", "root") {
            sign = "\\sqrt[n]"
            k = j + 3
        } else { return nil }
        return (sign, word(k) == "of" ? k + 1 : k)
    }

    func parseSqrt(_ i: Int) -> Read? {
        guard let root = rootStarts(i), let inner = parseFactor(root.at) else { return nil }
        let j = inner.end
        // How far the root reaches is not said: "the square root of x plus one", "... of k over m".
        var more = canJuxtapose(j) || word(j) == "times"
        if let op = takeOp(j), rootStarts(op.end) == nil { more = true }
        if let div = takeDiv(j), !(inner.latex.allSatisfy(\.isNumber) && isNumber(div)) { more = true }
        return ("\(root.sign){\(inner.latex)}" + (more ? mathUnsure : ""), j)
    }

    /// The sum from i equals one to n of i squared; the sum as i goes from one to n of i squared.
    func parseSigma(_ i: Int) -> Read? {
        let j = word(i) == "the" ? i + 1 : i
        guard ["sum", "summation"].contains(word(j)), isLetter(j + 2) else { return nil }
        let low: Int
        if word(j + 1) == "from", let rel = matchRelop(j + 3), rel.op == "=" {
            low = rel.end
        } else if word(j + 1) == "as", matchWords(j + 3, "goes", "from") {
            low = j + 5
        } else { return nil }
        guard let start = parseAtom(low), word(start.end) == "to" else { return nil }
        var end = word(start.end + 1) == "infinity" ? ("\\infty", start.end + 2) : parseAtom(start.end + 1)
        while let e = end, ["plus", "minus"].contains(word(e.end)) {
            end = parseAtom(e.end + 1).map { ("\(e.latex) \(word(e.end) == "plus" ? "+" : "-") \($0.latex)", $0.end) }
        }
        guard let end, word(end.end) == "of", let body = parseTerm(end.end + 1) else { return nil }
        // Whether "of i squared plus one" ends before the plus is not said.
        let more = takeOp(body.end) != nil || takeDiv(body.end) != nil
        return ("\\sum_{\(toks[j + 2].said) = \(start.latex)}^{\(end.latex)} \(body.latex)" + (more ? mathUnsure : ""), body.end)
    }

    func parseAbs(_ i: Int) -> Read? {
        let j = word(i) == "the" ? i + 1 : i
        guard word(j) == "absolute", ["value", "values"].contains(word(j + 1)) else { return nil }
        guard let inner = parseSum(word(j + 2) == "of" ? j + 3 : j + 2) else { return nil }
        return ("|\(inner.latex)|", inner.end)
    }

    func parseDeriv(_ i: Int) -> Read? {
        if word(i) == "d", word(i + 1) == "by", ["dx", "dt", "dy"].contains(word(i + 2)) {
            let v = word(i + 2).dropFirst()
            let j = word(i + 3) == "of" ? i + 4 : i + 3
            if let inner = parseSum(j) { return ("\\frac{d}{d\(v)}(\(inner.latex))", inner.end) }
            return ("\\frac{d}{d\(v)}", j)
        }
        if word(i) == "d", ["dx", "dt"].contains(word(i + 1)) {
            guard let inner = parseSum(word(i + 2) == "of" ? i + 3 : i + 2) else { return nil }
            return ("\\frac{d}{d\(word(i + 1).dropFirst())}(\(inner.latex))", inner.end)
        }
        if ["dy", "dx"].contains(word(i)), word(i + 1) == "by", ["dx", "dy", "dt"].contains(word(i + 2)) {
            return ("\\frac{\(word(i))}{\(word(i + 2))}", i + 3)
        }
        return nil
    }

    /// Argument of f of … . 'negative x' stays inside; a following function does not. With product, "omega t" is one argument.
    func parseArg(_ i: Int, product: Bool) -> Read? {
        var j = i
        var sign = ""
        if ["negative", "minus"].contains(word(j)) { sign = "-"; j += 1 }
        guard var arg = parseFactor(j) else { return nil }
        if product { arg = withFactors(arg) }
        if joinsProduct(arg.end) { arg.latex += mathUnsure }   // "f of x y"
        if !sign.isEmpty, !arg.latex.hasPrefix("-") { arg.latex = "-" + arg.latex }
        while ["plus", "minus"].contains(word(arg.end)) {
            j = arg.end
            if startsFunction(j + 1) || (startsFunction(j + 2) && canJuxtapose(j + 2)) { break }   // "f of x plus 2 g of x"
            if matchWords(j, "plus", "or", "minus") { arg.latex += mathUnsure; break }   // inside the brackets or after them
            guard var nxt = parseFactor(j + 1) else { break }
            if product { nxt = withFactors(nxt) }   // "k x minus omega t"
            if ["times", "over", "divided"].contains(word(nxt.end)) {
                if product { arg.latex += mathUnsure }   // "sine of x plus y over 2"
                break
            }
            // "F of x plus C" adds it to the function, "f of x plus h" does not.
            if nxt.end == j + 2, ["c", "k", "l"].contains(word(j + 1)) { arg.latex += mathUnsure; break }
            arg = ("\(arg.latex) \(word(j) == "plus" ? "+" : "-") \(nxt.latex)", nxt.end)
        }
        return arg
    }

    func parseFunc(_ i: Int) -> Read? {
        let w = word(i), trig = mathFuncs[w] != nil
        let name: String
        var coeff = ""
        if let fn = mathFuncs[w] {
            name = fn
        } else if mathNumeral(w) == .lettered, !mathEnglishLetters.contains(String(w.suffix(1))) {
            coeff = String(w.dropLast())
            name = String(toks[i].said.suffix(1))
        } else if isLetter(i) {
            name = toks[i].said
        } else { return nil }
        let j = i + 1
        if word(j) == "of" || (word(j) == "at" && mathFunctionsAt.contains(trig ? w : String(w.suffix(1)))) {
            guard var arg = parseArg(j + 1, product: trig) else { return nil }
            // "cosine of pi over two" → cos(π/2); not "f of x over delta x"
            if trig, let div = takeDiv(arg.end), let den = parseFactor(div) {
                arg = ("\\frac{\(arg.latex)}{\(den.latex)}" + (joinsProduct(den.end) ? mathUnsure : ""), den.end)   // "cosine of pi over 2 n"
            }
            return ("\(coeff)\(name)(\(arg.latex))", arg.end)
        }
        // "sine x", "sin 0", "cosine pi"
        if trig, !mathFuncsNeedOf.contains(w), let first = parseFactor(j) {
            let arg = withFactors(first)
            return ("\(name)(\(arg.latex))", arg.end)
        }
        return nil
    }

    func parseFactor(_ i: Int) -> Read? {
        if let known = factors[i] { return known }
        let found = readFactor(i)
        factors.updateValue(found, forKey: i)
        return found
    }

    private func readFactor(_ i: Int) -> Read? {
        guard i < n else { return nil }
        var j = i
        var sign = ""
        // unary minus, but not a binary minus after a completed term (caller handles that)
        if ["minus", "negative"].contains(word(j)), parseFactor(j + 1) != nil { sign = "-"; j += 1 }
        var got = parseDeriv(j) ?? parseAbs(j) ?? parseSqrt(j) ?? parseSigma(j) ?? parseFunc(j) ?? parseAtom(j)
        if got == nil, word(j) == "quantity", let inner = parseSum(j + 1), inner.latex.contains("+") || inner.latex.contains("-") {
            // Where the quantity ends is not said: "x plus h squared", "x plus one over two".
            let more = ["^", "\\cdot", "\\frac"].contains(where: inner.latex.contains) || takeDiv(inner.end) != nil || word(inner.end) == "times"
            got = ("(\(inner.latex))" + (more ? mathUnsure : ""), inner.end)
        }
        guard let got else { return nil }
        let power = applyPowers(got.latex, got.end, from: j)
        return (sign + power.latex, power.end)
    }

    func parseTerm(_ i: Int) -> Read? {
        guard var term = parseFactor(i) else { return nil }
        while term.end < n {
            if word(term.end) == "times" {
                guard let nxt = parseFactor(term.end + 1) else { break }
                term = ("\(term.latex) \\cdot \(nxt.latex)", nxt.end)
                // "two times a b"
                while canJuxtapose(term.end), let more = parseFactor(term.end) { term = ("\(term.latex) \(more.latex)", more.end) }
                continue
            }
            guard canJuxtapose(term.end), let nxt = parseFactor(term.end) else { break }
            term = (mathProduct(term.latex, nxt.latex), nxt.end)
        }
        return term
    }

    /// The word here is multiplied with the one before it: 2x, m a, 2 pi r. Two numbers never are.
    func canJuxtapose(_ j: Int) -> Bool {
        guard j > 0, j < n else { return false }
        let left = word(j - 1)
        guard isLetter(j - 1) || mathNumberWords[left] != nil || mathNumeral(left) != nil || mathGreek[left] != nil else { return false }
        return startsFunction(j) || isVariable(j) || mathGreek[word(j)] != nil
    }

    /// The letter here belongs to the exponent or argument before it. A function or a "d x" starts anew.
    func joinsProduct(_ j: Int) -> Bool { canJuxtapose(j) && !startsFunction(j) && word(j) != "d" }

    func withFactors(_ first: Read) -> Read {
        var out = first
        while joinsProduct(out.end), let nxt = parseFactor(out.end) { out = (mathProduct(out.latex, nxt.latex), nxt.end) }
        return out
    }

    func parseDenom(_ i: Int) -> Read? {
        guard let first = parseTerm(i) else { return nil }
        var latex = first.latex
        var j = first.end
        // "x plus one all squared" is one denominator; "a squared plus y squared" is not.
        var k = j
        var grouped = false
        while ["plus", "minus"].contains(word(k)) {
            guard let nxt = parseTerm(k + 1) else { break }
            k = nxt.end
            if word(k) == "all", ["squared", "cubed"].contains(word(k + 1)) { grouped = true; break }
            if takeDiv(k) != nil || matchRelop(k) != nil { break }
        }
        if grouped {
            while ["plus", "minus"].contains(word(j)), let nxt = parseTerm(j + 1) {
                latex = "\(latex) \(word(j) == "plus" ? "+" : "-") \(nxt.latex)"
                j = nxt.end
            }
        }
        if let whole = allSquared(latex, j) { return whole }
        return ["squared", "cubed"].contains(word(j)) ? applyPowers(latex, j, from: i) : (latex, j)
    }

    /// "a plus b all squared", "sine x all squared": raised as a whole.
    func allSquared(_ latex: String, _ j: Int) -> Read? {
        guard word(j) == "all", ["squared", "cubed"].contains(word(j + 1)) else { return nil }
        return (mathPower("(\(latex))", word(j + 1) == "squared" ? "2" : "3"), j + 2)
    }

    func parseSum(_ i: Int) -> Read? {
        guard var first = parseTerm(i) else { return nil }
        first = allSquared(first.latex, first.end) ?? first
        var parts = [first.latex]
        var ops: [String] = []
        var j = first.end
        var divided: [Int] = []   // the parts that are a fraction
        var grouped = false
        // term-level fractions: "x squared over a squared"
        func divideLast() {
            guard let div = takeDiv(j), let den = parseDenom(div) else { return }
            let top = parts[parts.count - 1]
            // "4 over 3 pi r cubed" has r cubed beside the fraction, "1 over 2 pi r" has r under it.
            let more = mathNumeral(String(top.drop { $0 == "-" })) == .number && isNumber(div) && canJuxtapose(div + 1)
            parts[parts.count - 1] = "\\frac{\(top)}{\(den.latex)}" + (more ? mathUnsure : "")
            divided.append(parts.count - 1)
            j = den.end
        }
        divideLast()
        var latex: String
        while true {
            while let op = takeOp(j) {
                if op.op == "\\pm" {
                    if let both = parsePlusMinus(mathJoined(parts, ops), op.end) { return both }
                    if word(op.end) == "root" { return (mathJoined(parts, ops) + mathUnsure, j) }
                    break
                }
                guard let nxt = parseTerm(op.end) else { break }
                ops.append(op.op)
                parts.append(nxt.latex)
                j = nxt.end
                divideLast()
            }
            latex = mathJoined(parts, ops)
            guard let whole = allSquared(latex, j) else { break }
            latex = whole.latex + (grouped ? mathUnsure : "")
            j = whole.end
            guard takeOp(j) != nil else { break }
            // "x plus h all squared minus x squared"
            (parts, ops, divided, grouped) = ([latex], [], [], true)
        }
        if divided.count == 1, divided[0] > 0, divided[0] < parts.count - 1 { latex += mathUnsure }   // "x plus one over x plus two"
        // "four x plus one divided by …" — division after a sum belongs to the whole sum
        let all = takeWholeDiv(j)
        if let div = (ops.isEmpty ? nil : takeDiv(j)) ?? all, let den = parseDenom(div) {
            // "x minus one all over x plus one": where what is under the bar ends is not said
            latex = "\\frac{\(latex)}{\(den.latex)}" + (all != nil && takeOp(den.end) != nil ? mathUnsure : "")
            j = den.end
        } else if !ops.isEmpty, parts[parts.count - 1].hasPrefix("\\frac"), !parts.dropLast().contains(where: { $0.hasPrefix("\\frac") }) {
            latex = liftLastFraction(parts, ops)
        }
        return (liftDifferenceQuotient(latex) ?? latex, j)
    }

    /// What follows "plus or minus". The roots of a quadratic are read as one fraction with the whole sum under the root.
    /// Any other sum or division after it can be read in two ways.
    func parsePlusMinus(_ before: String, _ i: Int) -> Read? {
        let root = rootStarts(i)
        guard let first = parseTerm(root?.at ?? i) else { return nil }
        var inner = first.latex
        var j = first.end
        var summed = false
        while root != nil, let op = takeOp(j), op.op != "\\pm" {
            guard let nxt = parseTerm(op.end) else { return (before + mathUnsure, j) }
            inner = "\(inner) \(op.op) \(nxt.latex)"
            j = nxt.end
            summed = true
        }
        var latex = "\(before) \\pm " + (root.map { "\($0.sign){\(inner)}" } ?? inner)
        let whole = takeWholeDiv(j)
        let den = (takeDiv(j) ?? whole).flatMap { parseDenom($0) }
        let sure = (den != nil || !summed) && (whole != nil || den == nil || before.hasPrefix("-")) && !(den.map { takeOp($0.end) != nil } ?? false)
        if let den {
            latex = "\\frac{\(latex)}{\(den.latex)}"
            j = den.end
        }
        return (latex + (sure ? "" : mathUnsure), j)
    }

    func liftLastFraction(_ parts: [String], _ ops: [String]) -> String {
        let last = parts[parts.count - 1]
        // The last "}{", as the pipeline's greedy pattern finds it.
        guard last.hasPrefix("\\frac{"), last.hasSuffix("}"), let split = last.range(of: "}{", options: .backwards) else { return mathJoined(parts, ops) }
        let num = last[last.index(last.startIndex, offsetBy: 6)..<split.lowerBound], den = last[split.upperBound..<last.index(before: last.endIndex)]
        guard !num.isEmpty, !den.isEmpty else { return mathJoined(parts, ops) }
        return "\\frac{\(mathJoined(Array(parts.dropLast()), Array(ops.dropLast()))) \(ops[ops.count - 1]) \(num)}{\(den)}"
    }

    func liftDifferenceQuotient(_ latex: String) -> String? {
        guard latex.contains("\\frac"), let m = mathDifferenceQuotient?.firstMatch(in: latex, range: NSRange(latex.startIndex..., in: latex)),
              m.numberOfRanges == 5 else { return nil }
        func g(_ i: Int) -> String { String(latex[Range(m.range(at: i), in: latex)!]) }
        return "\\frac{\(g(1)) \(g(2)) \(g(3))}{\(g(4))}"
    }

    func parseRelation(_ i: Int) -> Read? {
        guard var out = parseSum(i) else { return nil }
        while let rel = matchRelop(out.end), let rhs = parseSum(rel.end) {
            out = ("\(out.latex) \(rel.op) \(rhs.latex)", rhs.end)
        }
        return out
    }

    func parseLimit(_ i: Int) -> Read? {
        var j = word(i) == "the" ? i + 1 : i
        guard word(j) == "limit" else { return nil }
        j += 1
        let said = word(j) == "as"   // "limit x to 3" sets a bound
        if said { j += 1 }
        guard !isNumber(j), let variable = parseAtom(j) else { return nil }
        j = variable.end
        if matchWords(j, "goes", "to") { j += 2 } else if said, word(j) == "to" { j += 1 } else { return nil }
        guard let dest = parseAtom(j) ?? (word(j) == "infinity" ? ("\\infty", j + 1) : nil) else { return nil }
        return ("\\lim_{\(variable.latex) \\to \(dest.latex)}", dest.end)
    }

    /// Whether a formula can begin at this word, going by the words before it.
    func mayStart(_ i: Int) -> Bool {
        let w = word(i), nxt = word(i + 1), prev = word(i - 1), before = word(i - 2)
        if mathEnglishLetters.contains(w) {
            guard ["squared", "cubed", "plus", "minus", "times", "over", "equals", "divided", "to", "raised", "is"].contains(nxt) else { return false }
        } else if w != "the", mathStop.contains(w) { return false }
        if ["sub", "subscript", "base"].contains(prev) { return false }
        if w == "minus", i == 0, paused { return false }   // "f of b, minus f of a" takes it away from what came before the pause
        let letter = isLetter(i), number = isNumber(i)
        if letter || number, mathLabels.contains(prev), !["equals", "squared", "cubed"].contains(nxt) { return false }
        if number {
            // The end of a longer number, or of a numbered variable.
            if isNumber(i - 1) || isLetter(i - 1) || mathNumberBefore.contains(prev) || mathGreek[prev] != nil { return false }
            if w == "one", ["is", "equals", "less", "greater"].contains(nxt), !["", "say", "so", "and", "that"].contains(prev) { return false }   // "no one is less than …"
        }
        if letter, "abcdef".contains(w), ["plus", "minus"].contains(nxt), ["a", "an"].contains(prev) { return false }   // "she got an A minus"
        if w == "minus", isLetter(i - 1) || isNumber(i - 1) || (prev == "or" && before == "plus") { return false }   // it takes something away from what was not read
        let limits: Set<String> = ["to", "over", "from"]
        if letter, nxt == "of", limits.contains(prev), !mathFunctionsAt.contains(w) { return false }   // "the integral from a to b of f of x"
        // What is inside the brackets of a function that was not read.
        if prev == "of", !limits.contains(word(i - 3)), isLetter(i - 2) || mathLetterMarks.contains(before) || mathFuncs[before] != nil { return false }
        return true
    }

    /// Whether what was read as a formula is one, and not everyday words that can be read that way.
    func isFormula(_ start: Int, _ read: Read) -> Bool {
        let span = toks[start..<read.end], words = span.map(\.word), first = span[start], nxt = word(read.end)
        let small = first.said == first.word
        if words.count == 1 {
            if mathNumeral(first.word) == .lettered { return small && mathAfterNumber.contains(String(first.word.suffix(1))) }
            if mathIsLetter(first.word) { return small && !mathEnglishLetters.contains(first.word) && (mathAfterNumber.contains(first.word) || !isNumber(start - 1)) }
            return mathGreek[first.word] != nil && !mathGreekWords.contains(first.word)
        }
        if first.said == "I", !read.latex.contains("="), !read.latex.contains("^") { return false }   // "my wife and I plus two kids"
        let prev = word(start - 1)
        if nxt == "factorial" || (words[words.count - 1] == "pi" && mathPiNouns.contains(nxt)) { return false }   // "one over n factorial", "two pi bonds"
        if mathFuncs[words[0]] != nil, prev.hasSuffix("'s") || prev.hasSuffix("\u{2019}s") { return false }   // "the captain's log of 1805"
        if words.count == 3, words[1] == "over", !mathChoices.isDisjoint(with: [prev, word(start - 2), word(start - 3)]) { return false }
        let letters = words.map(mathIsLetter), greek = words.map { mathGreek[$0] != nil }, numbers = words.map(mathIsPlainNumber)
        let named = zip(letters, greek).map { $0 || $1 }
        if named.allSatisfy({ $0 }) {
            if words[0] == "delta" { return words.count == 2 && letters[1] }
            return letters.contains(true) && span.allSatisfy { $0.said == $0.word } && !words.contains { $0 != "pi" && mathGreekWords.contains($0) }
        }
        if numbers[0], named.dropFirst().allSatisfy({ $0 }) {
            return first.word != "one" && span.dropFirst().allSatisfy { $0.said == $0.word && ($0.word == "pi" || mathAfterNumber.contains($0.word)) }
        }
        if letters[0], words[1] == "of" {
            if first.word == "u", !read.latex.contains("=") { return false }   // "U of T"
            if words.count == 3, letters[2], !small, span[start + 2].said != words[2] { return ["f", "g", "h", "p"].contains(first.word) }
            if words.count == 3, numbers[2] { return mathFunctionLetters.contains(first.word) && !["a", "an"].contains(prev) }   // "a p of 0.03" is its value
        }
        let has = Set(words)
        let counted = !named.contains(true) && !words.contains { mathNumeral($0) == .lettered }
        let plain = !read.latex.contains("^") && !read.latex.contains("\\sqrt") && read.end < n && !mathGoesOn.contains(nxt)
        // "we did 3 over 2 weeks", "log three entries", "the sin of one man"
        if counted, mathUnits.contains(nxt) || plain, words.contains(where: { $0 == "over" || $0 == "times" || mathFuncs[$0] != nil }) { return false }
        if mathUnits.contains(nxt), first.word == "a", numbers[numbers.count - 1] { return false }   // "a minus five degree day"
        let than: Set<String> = ["less", "greater", "than", "or", "equal", "to"]
        if has.contains("less") || has.contains("greater"), !has.contains("is"), zip(numbers, words).allSatisfy({ $0 || than.contains($1) }) { return false }   // "five less than ten"
        // It divides by, or takes away, the first of them only.
        return !(["over", "times", "by", "minus"].contains(prev)
            && (!has.isDisjoint(with: ["plus", "minus"]) || ["=", "<", ">", "\\leq", "\\geq"].contains(where: read.latex.contains)))
    }

    /// A formula here ends before the equals sign: "the rank of A equals 2", "log base 2 of 8 equals 3".
    func madeOf(_ i: Int) -> Bool {
        word(i - 1) == "of" && (mathMadeOf.contains(word(i - 2)) || word(i - 3) == "base" || word(i - 4) == "respect")
    }

    /// The brackets of a probability were not closed before this word: "P of A given B", "P of A and B".
    func eventGoesOn(_ k: Int) -> Bool {
        if word(k) == "given" { return (k - 6..<k - 1).contains { mathEvents.contains(word($0)) && word($0 + 1) == "of" } }
        return ["and", "or", "intersect", "union"].contains(word(k)) && isLetter(k - 1) && word(k - 2) == "of" && mathEvents.contains(word(k - 3))
            && isLetter(k + 1) && word(k + 2) != "of"
    }

    /// What is multiplied here has a mark or a number that was not read: "4 pi epsilon 0".
    func breaksOff(_ k: Int) -> Bool {
        let left = word(k - 1)
        guard (isLetter(k) && !mathEnglishLetters.contains(word(k))) || mathGreek[word(k)] != nil, isMarked(k) else { return false }
        return isLetter(k - 1) || isNumber(k - 1) || mathNumeral(left) == .lettered || mathGreek[left] != nil
    }

    func spans(from at: Int) -> [MathSpan] {
        var found: [MathSpan] = []
        var i = 0
        while i < n {
            let w = toks[i].word
            guard mathStarters.contains(w) || mathIsLetter(w) || mathNumeral(w) != nil else { i += 1; continue }
            var parsed: Read?
            if mayStart(i) {
                parsed = parseLimit(i) ?? (madeOf(i) ? parseSum(i) : parseRelation(i))
            }
            if eventGoesOn(parsed?.end ?? i) { break }
            guard let parsed else {
                if word(i) == "root", isNumber(i + 1) || !mathOneRoot.contains(word(i - 1)), parseFactor(i + 1) != nil { break }   // "root 2 over 2"
                if mathSumWords.contains(word(i)), ["from", "over", "as"].contains(word(i + 1)) { break }
                i += 1
                continue
            }
            if parsed.latex.contains(mathUnsure) || (parsed.end - i > 1 && breaksOff(parsed.end)) { break }   // and the rest of it would be half a formula
            if isFormula(i, parsed) { found.append(MathSpan(from: at + i, to: at + parsed.end, latex: parsed.latex)) }
            i = parsed.end
        }
        return found
    }
}

/// Spoken turn → the same line with formulas as $LaTeX$, plus the word spans they replace.
func convertSpokenMath(_ text: String) -> SpokenMath {
    let toks = mathTokenize(text)
    var spans: [MathSpan] = []
    var at = 0
    for (i, tok) in toks.enumerated() where !tok.punct.isEmpty || i + 1 == toks.count {   // a formula ends at the latest where the speaker paused
        spans += MathParser(Array(toks[at...i]), paused: at > 0).spans(from: at)
        at = i + 1
    }
    guard !spans.isEmpty else { return SpokenMath(text: text, spans: []) }
    var pieces: [String] = []
    var i = 0
    var si = 0
    while i < toks.count {
        if si < spans.count, spans[si].from == i {
            let sp = spans[si]
            pieces.append("$\(sp.latex)$" + toks[sp.to - 1].punct)
            i = sp.to
            si += 1
            continue
        }
        pieces.append(toks[i].raw)
        i += 1
    }
    return SpokenMath(text: pieces.joined(separator: " "), spans: spans)
}

func loadMathSpans(_ raw: Any?) -> [MathSpan] {
    guard let arr = raw as? [[String: Any]] else { return [] }
    return arr.compactMap { s in
        guard let latex = s["latex"] as? String, !latex.isEmpty else { return nil }
        let from = (s["from"] as? Int) ?? (s["from"] as? NSNumber)?.intValue
        let to = (s["to"] as? Int) ?? (s["to"] as? NSNumber)?.intValue
        guard let from, let to, to > from else { return nil }
        return MathSpan(from: from, to: to, latex: latex)
    }
}

// MARK: render LaTeX as readable notation

private func mathTable(_ from: String, _ to: String) -> [Character: Character] {
    Dictionary(zip(from, to), uniquingKeysWith: { a, _ in a })
}
/// The scripts the system font has a character for. Any other one is written `^(k)` or `_(eq)`, and `mathNotation` raises or lowers it.
private let mathSuperscripts = mathTable("0123456789+-=()ni", "⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ⁿⁱ")
private let mathSubscripts = mathTable("0123456789+-=()", "₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎")
/// A space between two names, sin x or L dI/dt, which `settleMath` drops beside a sign. The second one also stays before a bracket.
private let softSpace = "\u{E000}", fractionSpace = "\u{E001}"
/// A hyphen in words, which is no minus.
private let wordHyphen = "\u{2011}"
private let mathSymbols: [String: String] = [
    "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "varepsilon": "ε", "zeta": "ζ",
    "theta": "θ", "vartheta": "θ", "iota": "ι", "lambda": "λ", "mu": "μ", "xi": "ξ", "pi": "π", "sigma": "σ",
    "phi": "φ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω", "rho": "ρ", "tau": "τ", "upsilon": "υ",
    "eta": "η", "kappa": "κ", "nu": "ν", "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ",
    "Pi": "Π", "Sigma": "Σ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω", "ell": "ℓ", "hbar": "ℏ", "infty": "∞",
    "pm": "±", "mp": "∓", "ast": "*", "partial": "∂", "nabla": "∇",
    "circ": "∘", "degree": "°", "prime": "′", "emptyset": "∅", "varnothing": "∅", "forall": "∀", "exists": "∃", "neg": "¬", "lnot": "¬",
    "dots": "…", "ldots": "…", "cdots": "⋯", "vdots": "⋮", "ddots": "⋱", "dagger": "†", "angle": "∠",
    "langle": "⟨", "rangle": "⟩", "lfloor": "⌊", "rfloor": "⌋", "lceil": "⌈", "rceil": "⌉", "vert": "|", "lvert": "|",
    "rvert": "|", "mid": "|", "Vert": "‖", "lVert": "‖", "rVert": "‖", "lbrace": "{", "rbrace": "}", "backslash": "\\",
    "quad": "\u{2003}", "qquad": "\u{2003}", "Re": "Re", "Im": "Im", "bot": "⊥", "top": "⊤", "therefore": "∴", "because": "∵",
]
private let mathSums: [String: String] = ["sum": "∑", "prod": "∏", "int": "∫", "iint": "∬", "iiint": "∭", "oint": "∮"]
/// Written with a space on both sides, however the LaTeX was spaced.
private let mathRelations: [String: String] = [
    "cdot": "·", "times": "×", "div": "÷",
    "to": "→", "rightarrow": "→", "longrightarrow": "→", "leftarrow": "←", "gets": "←", "leftrightarrow": "↔", "mapsto": "↦", "rightleftharpoons": "⇌",
    "Rightarrow": "⇒", "Longrightarrow": "⇒", "implies": "⇒", "Leftarrow": "⇐", "impliedby": "⇐",
    "Leftrightarrow": "⇔", "Longleftrightarrow": "⇔", "iff": "⇔", "uparrow": "↑", "downarrow": "↓",
    "le": "≤", "leq": "≤", "leqslant": "≤", "ge": "≥", "geq": "≥", "geqslant": "≥", "ne": "≠", "neq": "≠",
    "approx": "≈", "equiv": "≡", "sim": "∼", "simeq": "≃", "cong": "≅", "propto": "∝", "ll": "≪", "gg": "≫",
    "perp": "⊥", "parallel": "∥", "in": "∈", "notin": "∉", "ni": "∋", "subset": "⊂", "subseteq": "⊆",
    "supset": "⊃", "supseteq": "⊇", "cup": "∪", "cap": "∩", "setminus": "∖", "land": "∧", "wedge": "∧", "lor": "∨",
    "vee": "∨", "oplus": "⊕", "otimes": "⊗", "bmod": "mod", "mod": "mod", "colon": ":",
]
private let mathFunctions: Set<String> = [
    "sin", "cos", "tan", "sec", "csc", "cot", "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh", "coth",
    "log", "ln", "lg", "exp", "lim", "limsup", "liminf", "max", "min", "sup", "inf", "arg", "det", "dim", "ker", "deg", "gcd", "Pr",
]
/// One mark over a letter, as in a vector or a mean.
private let mathAccents: [String: String] = [
    "vec": "\u{20D7}", "overrightarrow": "\u{20D7}", "hat": "\u{0302}", "widehat": "\u{0302}", "bar": "\u{0304}", "overline": "\u{0304}",
    "tilde": "\u{0303}", "widetilde": "\u{0303}", "dot": "\u{0307}", "ddot": "\u{0308}",
]
/// Commands that only change how the formula is set.
private let mathSilent: Set<String> = [
    "displaystyle", "textstyle", "scriptstyle", "limits", "nolimits", "big", "Big", "bigg", "Bigg", "bigl", "bigr", "Bigl", "Bigr",
    "biggl", "biggr", "Biggl", "Biggr", "middle", "nonumber", "hline", "strut", "rm", "bf", "it", "cal",
]

private struct LatexCursor {
    let chars: [Character]
    var i = 0
    init(_ s: String) { chars = Array(s) }
    var done: Bool { i >= chars.count }
    func peek() -> Character? { done ? nil : chars[i] }
    mutating func next() -> Character? {
        guard !done else { return nil }
        defer { i += 1 }
        return chars[i]
    }
    mutating func skipSpaces() {
        while let c = peek(), c.isWhitespace { i += 1 }
    }
    /// `{…}` as it was written, without its braces.
    mutating func rawGroup() -> String? {
        skipSpaces()
        guard peek() == "{" else { return nil }
        _ = next()
        var depth = 1, inner = ""
        while let n = next() {
            if n == "\\", let after = next() { inner.append(n); inner.append(after); continue }
            if n == "{" { depth += 1 } else if n == "}" { depth -= 1; if depth == 0 { break } }
            inner.append(n)
        }
        return inner
    }
    /// The LaTeX up to `\end{name}`, which is taken too.
    mutating func body(of name: String) -> String {
        let end = Array("\\end{\(name)}")
        var inner: [Character] = []
        while !done {
            if chars[i...].starts(with: end) { i += end.count; break }
            inner.append(chars[i]); i += 1
        }
        return String(inner)
    }
}

private func latexGroup(_ c: inout LatexCursor) -> String {
    if let inner = c.rawGroup() { return latexNotation(inner) }
    guard let ch = c.peek() else { return "" }
    if ch == "\\" { return settleMath(latexCommand(&c)) }
    _ = c.next()
    return String(ch)
}

/// A matrix, a vector in columns, or cases: `[1, 2; 3, 4]`, `(1, 2, 3)`.
private func latexTable(_ name: String, _ body: String) -> String {
    var rows: [[String]] = [[]], cell = "", depth = 0
    var c = LatexCursor(body)
    if name == "array" { _ = c.rawGroup() }
    while let ch = c.next() {
        if ch == "\\", let after = c.next() {
            if after == "\\", depth == 0 { rows[rows.count - 1].append(cell); cell = ""; rows.append([]) } else { cell.append(ch); cell.append(after) }
            continue
        }
        if ch == "{" { depth += 1 } else if ch == "}" { depth -= 1 }
        if ch == "&", depth == 0 { rows[rows.count - 1].append(cell); cell = ""; continue }
        cell.append(ch)
    }
    rows[rows.count - 1].append(cell)
    let shown = rows.map { $0.map(latexNotation).filter { !$0.isEmpty } }.filter { !$0.isEmpty }
    let matrix = name.hasSuffix("matrix") || name == "array"
    let wide = shown.contains { $0.count > 1 }
    /// x² if x > 0, but x, x > 0.
    func aCase(_ cells: [String]) -> String {
        cells.dropFirst().reduce(cells[0]) { $0 + ($0.last == "," || $1.range(of: #"^\p{L}{2}"#, options: .regularExpression) != nil ? " " : ", ") + $1 }
    }
    let text = shown.map { name == "cases" ? aCase($0) : $0.joined(separator: matrix ? ", " : " ") }.joined(separator: matrix && !wide ? ", " : "; ")
    switch name {
    case "pmatrix": return "(\(text))"
    case "bmatrix", "array": return "[\(text)]"
    case "vmatrix": return "|\(text)|"
    case "cases": return "{ \(text)"
    default: return text
    }
}

private func isMathOperator(_ c: Character) -> Bool { "+-±∓·×÷*/=<>→⇒⇔≤≥≠≈∈,; \u{2003}".contains(c) }
/// 1 for a bracket that opens, -1 for one that closes, also under an accent. (0,1] is a pair.
private func bracketStep(_ c: Character) -> Int {
    switch c.unicodeScalars.first { case "(", "[": return 1; case ")", "]": return -1; default: return 0 }
}
private func isMathScript(_ c: Character) -> Bool { "⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ⁿⁱ₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎".contains(c) }

/// The part of a fraction, in brackets when it would read as something else without them.
private func fractionPart(_ s: String, under: Bool) -> String {
    var depth = 0, open = false
    for (i, ch) in s.enumerated() {
        if ch == "(" { depth += 1 } else if ch == ")" { depth -= 1 } else if depth == 0, isMathOperator(ch), !(i == 0 && ch == "-") { open = true }
    }
    if open { return "(\(s))" }
    guard under else { return s }
    // Below the line, 2a and xy need brackets. A number, one letter, dx, F_y and sin(x) don't.
    var bare = s.replacingOccurrences(of: #"[\^_]\([^()]*\)|[\^_]\w"#, with: "", options: .regularExpression)
    bare.removeAll { isMathScript($0) || $0 == "'" || $0 == "′" }
    // f(x), sin(x + 1) and (x + 1) are one thing. 2(x + 1) and n(n + 1) are products.
    if let arg = bare.range(of: #"\([^()]*\)$"#, options: .regularExpression) {
        let name = String(bare[..<arg.lowerBound])
        let product = name.contains { $0.isNumber } || (!name.isEmpty && !mathFunctions.contains(name) && bare[arg].dropFirst().dropLast().contains(where: isMathOperator))
        if !product { bare.removeSubrange(arg) }
    }
    let plain = bare.count <= 1 || bare.allSatisfy { $0.isNumber || $0 == "." } || mathFunctions.contains(bare)
        || (bare.count == 2 && "d∂Δδ√".contains(bare.first!))
    return plain ? s : "(\(s))"
}

/// What a command stands for, with the spaces it asks for around it.
private func latexCommand(_ c: inout LatexCursor) -> String {
    guard c.peek() == "\\" else { return "" }
    _ = c.next()
    var name = ""
    while let ch = c.peek(), ch.isASCII, ch.isLetter { name.append(ch); _ = c.next() }
    if name.isEmpty {
        guard let ch = c.next() else { return "" }
        switch ch {
        case ",", ":", ";", ">", " ", "\n": return " "
        case "!", "(", ")", "[", "]": return ""
        case "|": return "‖"
        case "\\": return "; "
        default: return String(ch)
        }
    }
    if ["frac", "tfrac", "dfrac", "cfrac"].contains(name) {
        let a = latexGroup(&c), b = latexGroup(&c)
        let text = "\(fractionPart(a, under: false))/\(fractionPart(b, under: true))"
        let derivative = ["d", "∂"].contains(a.filter { !isMathScript($0) })   // d/dx(3x²), but 3/5 (800)
        return fractionSpace + text + (derivative ? softSpace : fractionSpace)
    }
    if ["binom", "tbinom", "dbinom"].contains(name) {
        let a = latexGroup(&c), b = latexGroup(&c)
        return "(\(a) choose \(b))"
    }
    if name == "sqrt" {
        c.skipSpaces()
        var root = ""
        if c.peek() == "[" {
            _ = c.next()
            while let ch = c.next(), ch != "]" { root.append(ch) }
            root = latexNotation(root)
        }
        let body = latexGroup(&c)
        let shown = body.count <= 2 && !body.contains(where: isMathOperator) ? body : "(\(body))"
        let index = ["", "2"].contains(root) ? "" : root.allSatisfy { mathSuperscripts[$0] != nil } ? String(root.map { mathSuperscripts[$0]! }) : "^(\(root))"
        return (index.isEmpty ? "" : fractionSpace) + index + "√\(shown)" + fractionSpace
    }
    if name == "left" || name == "right" {
        c.skipSpaces()
        if c.peek() == "\\" { return latexCommand(&c) }
        if let ch = c.next() { return ch == "." ? "" : String(ch) }
        return ""
    }
    if name == "begin" {
        let env = c.rawGroup() ?? ""
        return latexTable(env.replacingOccurrences(of: "*", with: ""), c.body(of: env))
    }
    if name == "end" { _ = c.rawGroup(); return "" }
    if ["text", "textbf", "textit", "textrm", "mbox"].contains(name) {
        // Words keep the spaces they were written with.
        return (c.rawGroup() ?? "").replacingOccurrences(of: #"(?<!\\)\$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\\([%&#_${}])"#, with: "$1", options: .regularExpression).replacingOccurrences(of: "-", with: wordHyphen)
    }
    if name == "operatorname" { return softSpace + latexGroup(&c) + softSpace }
    if name == "mathbb" {
        let set = latexGroup(&c)
        return ["R": "ℝ", "N": "ℕ", "Z": "ℤ", "Q": "ℚ", "C": "ℂ", "P": "ℙ", "E": "𝔼", "F": "𝔽"][set] ?? set
    }
    if ["mathrm", "mathbf", "mathit", "mathcal", "mathscr", "mathsf", "boldsymbol", "bm", "underbrace", "overbrace", "underline",
        "boxed", "cancel", "ensuremath"].contains(name) { return latexGroup(&c) }
    if ["overset", "underset", "stackrel"].contains(name) {
        let small = latexGroup(&c), sign = latexGroup(&c)
        return " " + applyScript(sign, small, superscript: name != "underset") + " "
    }
    if ["phantom", "hspace", "vspace", "label", "tag"].contains(name) { _ = c.rawGroup(); return "" }
    if name == "pmod" { return " (mod \(latexGroup(&c)))" }
    if name == "not" {
        c.skipSpaces()
        // \not\!\!\Rightarrow only moves the stroke closer. A script is no sign to strike out.
        var sign = ""
        while sign.isEmpty, let ch = c.peek(), ch != "_", ch != "^" { sign = latexGroup(&c).trimmingCharacters(in: .whitespaces) }
        return sign.isEmpty ? "" : " \((sign + "\u{0338}").precomposedStringWithCanonicalMapping) "   // ∉ and ⇏ are signs of their own
    }
    if let accent = mathAccents[name] {
        let body = latexGroup(&c)
        // Over several letters the mark goes on each: AB with an arrow is A⃗B⃗.
        guard body.count <= 3, body.allSatisfy({ $0.isLetter || $0.isNumber }) else { return name.hasPrefix("over") || name == "bar" ? "(\(body))\(accent)" : body }
        return body.map { $0.isNumber ? String($0) : "\($0)\(accent)" }.joined()
    }
    if mathSilent.contains(name) { return "" }
    if mathFunctions.contains(name) { return softSpace + (["limsup": "lim sup", "liminf": "lim inf"][name] ?? name) + softSpace }
    if let sign = mathSums[name] { return fractionSpace + sign + fractionSpace }
    if let sign = mathRelations[name] { return " \(sign) " }
    return mathSymbols[name] ?? name
}

private func applyScript(_ body: String, _ script: String, superscript: Bool) -> String {
    guard !script.isEmpty else { return body }
    if superscript, script == "∘" || script == "°" { return body + "°" }
    if superscript, script.allSatisfy({ $0 == "′" || $0 == "'" }) { return body + script }
    // A script is short, so only the space between two names stays.
    let tight = script.replacingOccurrences(of: #"(?<![\p{L}\p{N}]) | (?![\p{L}\p{N}])"#, with: "", options: .regularExpression)
    let table = superscript ? mathSuperscripts : mathSubscripts
    if tight.allSatisfy({ table[$0] != nil }) { return body + String(tight.map { table[$0]! }) }
    let mark = superscript ? "^" : "_"
    return (tight.count == 1 ? "\(body)\(mark)\(tight)" : "\(body)\(mark)(\(tight))") + softSpace
}

/// The spacing of a printed formula: a space around = and a minus between two things, none after the sign of -3.
private func settleMath(_ raw: String) -> String {
    var out = "", bars = 0
    let chars = Array(raw)
    func spaced(_ c: Character) -> Bool { c == " " || c == "\u{2003}" || String(c) == softSpace || String(c) == fractionSpace }
    /// Something ends here, so a letter after it is a new name and a minus after it is a subtraction.
    func ends(_ c: Character?) -> Bool {
        guard let c else { return false }
        return c.isLetter || c.isNumber || ")]}'′°!∞…%".contains(c) || isMathScript(c) || (c == "|" && bars % 2 == 0)
    }
    func starts(_ c: Character) -> Bool { c.isLetter || c.isNumber || "√∂∇∫∑∏∬∭∮∞⟨∀∃^".contains(c) || isMathScript(c) }
    var i = 0
    while i < chars.count {
        let c = chars[i]
        if spaced(c) {
            var j = i
            while j < chars.count, spaced(chars[j]) { j += 1 }
            let gap = chars[i..<j]
            i = j
            guard j < chars.count, !out.isEmpty, !out.hasSuffix(" ") else { continue }
            if gap.contains("\u{2003}") { out.append("\u{2003}") } else if gap.contains(" ") { out.append(" ") } else if ends(out.last), starts(chars[j]) || (chars[j] == "(" && gap.contains(Character(fractionSpace))) { out.append(" ") }
            continue
        }
        if c == "^" || c == "_", i + 1 < chars.count, chars[i + 1] == "(" {
            // A script is settled already, and stays without spaces.
            var depth = 0
            repeat {
                out.append(chars[i])
                depth += bracketStep(chars[i])
                i += 1
            } while i < chars.count && (depth > 0 || chars[i - 1] == c)
            continue
        }
        if c == "|" { bars += 1 }
        let before = out.last { $0 != " " }
        if "+-".contains(c), i + 1 < chars.count, chars[i + 1] == c { out += "\(c)\(c)"; i += 2; continue }   // i++ as typed
        if "=<>".contains(c) || ("+-±∓".contains(c) && ends(before)) {
            if c != "=" || !out.hasSuffix(" !") {   // a != b, but n! = 6
                while out.hasSuffix(" ") { out.removeLast() }
                if !out.isEmpty, out.last != ":" { out.append(" ") }
            }
            out.append(c)
            i += 1
            while i < chars.count, "=<>".contains(chars[i]) { out.append(chars[i]); i += 1 }   // ==, <=, +=, ->
            if i < chars.count, "^_".contains(chars[i]) || isMathScript(chars[i]) { continue }   // what stands over it
            while i < chars.count, spaced(chars[i]) { i += 1 }
            if i < chars.count { out.append(" ") }
            continue
        }
        out.append(c)
        i += 1
    }
    // "Δ x" is one thing. "θ cos" is two.
    return out.replacingOccurrences(of: #"(?<![\^_])([α-ωΑ-ΩΔ∂∇]) ([A-Za-z])(?![A-Za-z])"#, with: "$1$2", options: .regularExpression)
}

private func latexNotation(_ latex: String) -> String {
    var c = LatexCursor(latex)
    var out = "", onSum = false
    while let ch = c.peek() {
        if ch != "^", ch != "_" { onSum = false }
        if ch.isWhitespace || ch == "~" {
            _ = c.next()
            out.append(" ")
            continue
        }
        if ch == "\\" {
            out += latexCommand(&c)
            continue
        }
        if ch == "^" || ch == "_" {
            _ = c.next()
            let script = latexGroup(&c)
            // attach to the last atom
            while let last = out.last, String(last) == softSpace || String(last) == fractionSpace { out.removeLast() }
            if let last = out.last, "∑∏∫∬∭∮".contains(last) { onSum = true }
            var atom = ""
            while let last = out.last, last.isLetter || last.isNumber || "√)".contains(last) {
                atom.insert(last, at: atom.startIndex)
                out.removeLast()
            }
            out += applyScript(atom, script, superscript: ch == "^") + (mathFunctions.contains(atom) ? softSpace : "")
            // ∫₀¹ x: a sum keeps its distance from what is summed.
            if onSum { out += fractionSpace }
            continue
        }
        if ch == "{", let inner = c.rawGroup() {
            // An Anki card in the formula keeps its marks.
            if let card = inner.range(of: #"^\{c\d+::"#, options: .regularExpression), inner.hasSuffix("}") {
                out += "{" + inner[card] + latexNotation(String(inner[card.upperBound...].dropLast())) + "}}"
            } else { out += latexNotation(inner) }
            continue
        }
        _ = c.next()
        if ch != "}", ch != "&" { out.append(ch) }
    }
    return settleMath(out)
}

/// One LaTeX formula, without dollar signs, as readable notation.
func renderLatex(_ latex: String) -> String {
    var out = latexNotation(latex).replacingOccurrences(of: wordHyphen, with: "-")
    out.removeAll { String($0) == softSpace || String($0) == fractionSpace }
    return out
}

/// The LaTeX of a formula, on the whole of its notation.
let mathNotationKey = NSAttributedString.Key("lecternMath")

/// The same notation to look at: `_y` and `^(k+1)` as small letters below and above the line. The text itself keeps
/// its marks, too small to see, so a copied formula still says which letters are the script.
func mathNotation(_ latex: String, _ attrs: [NSAttributedString.Key: Any]) -> NSAttributedString {
    let out = NSMutableAttributedString(string: renderLatex(latex), attributes: attrs)
    out.addAttribute(mathNotationKey, value: latex, range: NSRange(location: 0, length: out.length))
    guard let font = attrs[.font] as? NSFont, out.string.contains(where: { $0 == "^" || $0 == "_" }) else { return out }
    let text = out.string as NSString
    func at(_ i: Int) -> String { text.substring(with: NSRange(location: i, length: 1)) }
    func hide(_ i: Int) { out.addAttributes([.font: NSFont.systemFont(ofSize: 0.01), .foregroundColor: NSColor.clear], range: NSRange(location: i, length: 1)) }
    func set(_ range: NSRange, size: CGFloat, base: CGFloat) {
        var i = range.location
        while i < NSMaxRange(range) {
            guard at(i) == "^" || at(i) == "_", i + 1 < NSMaxRange(range) else { i += 1; continue }
            var inner = text.rangeOfComposedCharacterSequence(at: i + 1), after = NSMaxRange(inner)
            guard inner.location > i else { i = after; continue }
            if at(i + 1) == "(" {
                var depth = 0, close = i + 1
                while close < NSMaxRange(range) {
                    depth += at(close).first.map(bracketStep) ?? 0
                    if depth == 0 { break }
                    close += 1
                }
                guard close < NSMaxRange(range), at(close) == ")" else { i += 1; continue }
                hide(i + 1); hide(close)
                inner = NSRange(location: i + 2, length: close - i - 2)
                after = close + 1
            }
            let small = size * 0.72, line = base + size * (at(i) == "^" ? 0.34 : -0.16)
            hide(i)
            out.addAttributes([.font: NSFont(descriptor: font.fontDescriptor, size: small) ?? font, .baselineOffset: line], range: inner)
            set(inner, size: small, base: line)
            i = after
        }
    }
    set(NSRange(location: 0, length: text.length), size: font.pointSize, base: 0)
    return out
}

/// The text cut at its `$...$`, in order. The dollar signs of a formula are left out, and one without a partner stays in the text.
/// A mark or another character can join the dollar sign beside it, which is none then: such a text is read by character.
private func mathStretches(_ text: String) -> [(text: String, isMath: Bool)] {
    var text = text
    let found: [(text: String, isMath: Bool)]? = text.withUTF8 { bytes in
        var out: [(text: String, isMath: Bool)] = []
        var from = 0
        var open: Int?
        func add(_ range: Range<Int>, isMath: Bool) {
            out.append((String(decoding: UnsafeBufferPointer(rebasing: bytes[range]), as: UTF8.self), isMath))
        }
        for i in bytes.indices where bytes[i] == 0x24 {
            guard i == 0 || bytes[i - 1] < 0x80, i + 1 == bytes.count || bytes[i + 1] < 0x80 else { return nil }
            guard let start = open else { open = i; continue }
            if from < start { add(from..<start, isMath: false) }
            add(start + 1..<i, isMath: true)
            from = i + 1
            open = nil
        }
        if from < bytes.count { add(from..<bytes.count, isMath: false) }
        return out
    }
    return found ?? mathStretchesByCharacter(text)
}

private func mathStretchesByCharacter(_ text: String) -> [(text: String, isMath: Bool)] {
    var out: [(text: String, isMath: Bool)] = []
    var from = text.startIndex
    while let start = text[from...].firstIndex(of: "$"), let close = text[text.index(after: start)...].firstIndex(of: "$") {
        if from < start { out.append((String(text[from..<start]), false)) }
        out.append((String(text[text.index(after: start)..<close]), true))
        from = text.index(after: close)
    }
    if from < text.endIndex { out.append((String(text[from...]), false)) }
    return out
}

/// Replace `$...$` with readable notation. Dollar signs never remain.
func renderMathInText(_ text: String) -> String {
    mathStretches(text).map { $0.isMath ? renderLatex($0.text) : $0.text }.joined()
}

/// `$...$` rendered in italic, the rest in the surrounding body attributes.
func appendRenderedMath(_ out: NSMutableAttributedString, _ text: String,
                        body: [NSAttributedString.Key: Any],
                        math: [NSAttributedString.Key: Any]) {
    for part in mathStretches(text) {
        out.append(part.isMath ? mathNotation(part.text, math) : NSAttributedString(string: part.text, attributes: body))
    }
}

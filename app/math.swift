// Spoken maths → LaTeX, and LaTeX → readable notation for the Lectures preview.
// The pipeline stores the same LaTeX in each transcript JSON (`math`, `math_spans`).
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
private let mathFuncsNeedOf: Set<String> = [
    "tangent", "tan", "secant", "sec", "cosecant", "csc", "cotangent", "cot",
]
private let mathOrdinals: [String: String] = [
    "first": "1", "second": "2", "third": "3", "fourth": "4", "fifth": "5",
    "sixth": "6", "seventh": "7", "eighth": "8", "ninth": "9", "tenth": "10",
]
private let mathNumberWords: [String: String] = [
    "zero": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5",
    "six": "6", "seven": "7", "eight": "8", "nine": "9", "ten": "10",
    "eleven": "11", "twelve": "12",
]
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

private struct MathTok {
    let raw: String
    let word: String
    let punct: String
    let index: Int
}

private func mathTokenize(_ text: String) -> [MathTok] {
    text.split(whereSeparator: \.isWhitespace).enumerated().map { i, part in
        let raw = String(part)
        var body = raw
        var punct = ""
        while let last = body.last, ".,;:!?".contains(last) {
            punct = String(last) + punct
            body.removeLast()
        }
        return MathTok(raw: raw, word: body.lowercased(), punct: punct, index: i)
    }
}

private func mathIsNumber(_ w: String) -> Bool {
    w.range(of: #"^\d+(\.\d+)?$"#, options: .regularExpression) != nil
        || w.range(of: #"^\d+(\.\d+)?[A-Za-z]$"#, options: .regularExpression) != nil
        || mathNumberWords[w] != nil
}

private func mathIsLetter(_ w: String) -> Bool {
    w.range(of: #"^[A-Za-z]$"#, options: .regularExpression) != nil
}

private func mathIsVar(_ tok: MathTok) -> Bool {
    if tok.word.range(of: #"^\d+(\.\d+)?[A-Za-z]$"#, options: .regularExpression) != nil { return true }
    return mathIsLetter(tok.word) && !mathEnglishLetters.contains(tok.word)
}

private func mathAtomLatex(_ tok: MathTok) -> String? {
    if let m = tok.word.range(of: #"^(\d+(?:\.\d+)?)([A-Za-z])$"#, options: .regularExpression) {
        let s = String(tok.word[m])
        return s
    }
    if tok.word.range(of: #"^\d+(\.\d+)?$"#, options: .regularExpression) != nil { return tok.word }
    if let n = mathNumberWords[tok.word] { return n }
    if let g = mathGreek[tok.word] { return g }
    if mathIsVar(tok) { return tok.word }
    return nil
}

private func mathPower(_ base: String, _ exp: String) -> String {
    if base.count == 1 || (base.count == 2 && base.first?.isNumber == true) {
        return exp.count == 1 ? "\(base)^\(exp)" : "\(base)^{\(exp)}"
    }
    if base.hasPrefix("\\") && !base.contains("{") && !base.contains("(") {
        return exp.count == 1 ? "\(base)^\(exp)" : "\(base)^{\(exp)}"
    }
    return exp.count == 1 ? "(\(base))^\(exp)" : "(\(base))^{\(exp)}"
}

private final class MathParser {
    let toks: [MathTok]
    init(_ toks: [MathTok]) { self.toks = toks }
    var n: Int { toks.count }

    func peek(_ i: Int) -> MathTok? { (0..<n).contains(i) ? toks[i] : nil }
    func word(_ i: Int) -> String { peek(i)?.word ?? "" }

    func startsFunction(_ i: Int) -> Bool {
        let w = word(i)
        if mathFuncs[w] != nil { return true }
        if let t = peek(i), mathIsLetter(t.word), word(i + 1) == "of", i + 2 < n { return true }
        if w.range(of: #"^\d+(\.\d+)?[A-Za-z]$"#, options: .regularExpression) != nil,
           word(i + 1) == "of", i + 2 < n { return true }
        return false
    }

    func parseDelta(_ i: Int) -> (String, Int)? {
        guard word(i) == "delta" else { return nil }
        if let nxt = peek(i + 1), mathIsLetter(nxt.word) { return ("\\Delta \(nxt.word)", i + 2) }
        return ("\\Delta", i + 1)
    }

    func parseAtom(_ i: Int) -> (String, Int)? {
        guard i < n else { return nil }
        if let d = parseDelta(i) { return d }
        let t = toks[i]
        if let latex = mathAtomLatex(t) { return (latex, i + 1) }
        if let fn = mathFuncs[t.word], !mathFuncsNeedOf.contains(t.word), word(i + 1) != "of" {
            return (fn, i + 1)
        }
        return nil
    }

    func applyPowers(_ latex: String, _ j0: Int) -> (String, Int) {
        var latex = latex
        var j = j0
        while j < n {
            let w = word(j)
            if w == "squared" { latex = mathPower(latex, "2"); j += 1; continue }
            if w == "cubed" { latex = mathPower(latex, "3"); j += 1; continue }
            if w == "to", word(j + 1) == "the" {
                var k = j + 2
                if word(k) == "power" {
                    k += 1
                    if word(k) == "of" { k += 1 }
                }
                var exp: String?
                if let o = mathOrdinals[word(k)] { exp = o; k += 1 }
                else if let t = peek(k), mathIsNumber(t.word) || mathIsVar(t) {
                    exp = mathAtomLatex(t) ?? t.word
                    k += 1
                }
                if let exp {
                    latex = mathPower(latex, exp)
                    j = k
                    continue
                }
            }
            break
        }
        return (latex, j)
    }

    func parsePower(_ i: Int) -> (String, Int)? {
        guard let base = parseAtom(i) else { return nil }
        return applyPowers(base.0, base.1)
    }

    func parseSqrt(_ i: Int) -> (String, Int)? {
        if word(i) == "square", word(i + 1) == "root" {
            var j = i + 2
            if word(j) == "of" { j += 1 }
            guard let inner = parseFactor(j) ?? parseAtom(j) else { return nil }
            return ("\\sqrt{\(inner.0)}", inner.1)
        }
        if word(i) == "cube", word(i + 1) == "root" {
            var j = i + 2
            if word(j) == "of" { j += 1 }
            guard let inner = parseFactor(j) ?? parseAtom(j) else { return nil }
            return ("\\sqrt[3]{\(inner.0)}", inner.1)
        }
        return nil
    }

    func parseDeriv(_ i: Int) -> (String, Int)? {
        if word(i) == "d", word(i + 1) == "by", ["dx", "dt", "dy"].contains(word(i + 2)) {
            let v = String(word(i + 2).dropFirst())
            var j = i + 3
            if word(j) == "of" { j += 1 }
            if let inner = parseExpr(j) { return ("\\frac{d}{d\(v)}(\(inner.0))", inner.1) }
            return ("\\frac{d}{d\(v)}", j)
        }
        if word(i) == "d", ["dx", "dt"].contains(word(i + 1)) {
            let v = String(word(i + 1).dropFirst())
            var j = i + 2
            if word(j) == "of" { j += 1 }
            guard let inner = parseExpr(j) else { return nil }
            return ("\\frac{d}{d\(v)}(\(inner.0))", inner.1)
        }
        if ["dy", "dx"].contains(word(i)), word(i + 1) == "by", ["dx", "dy", "dt"].contains(word(i + 2)) {
            return ("\\frac{\(word(i))}{\(word(i + 2))}", i + 3)
        }
        return nil
    }

    func parseArg(_ i: Int) -> (String, Int)? {
        guard let first = parseFactor(i) else { return nil }
        var latex = first.0
        var j = first.1
        while j < n, ["plus", "minus"].contains(word(j)) {
            if startsFunction(j + 1) || mathFuncs[word(j + 1)] != nil { break }
            let op = word(j) == "plus" ? "+" : "-"
            guard let nxt = parseFactor(j + 1) else { break }
            if ["times", "over", "divided"].contains(word(nxt.1)) { break }
            latex = "\(latex) \(op) \(nxt.0)"
            j = nxt.1
        }
        return (latex, j)
    }

    func parseFunc(_ i: Int) -> (String, Int)? {
        let w = word(i)
        var name: String?
        var coeff = ""
        if let fn = mathFuncs[w] {
            name = fn
        } else if let m = w.range(of: #"^(\d+(?:\.\d+)?)([A-Za-z])$"#, options: .regularExpression) {
            let num = String(w[m]).dropLast()
            let letter = String(w.last!)
            if !mathEnglishLetters.contains(letter.lowercased()) {
                coeff = String(num)
                name = letter
            }
        } else if let t = peek(i), mathIsLetter(t.word), !mathEnglishLetters.contains(w) {
            name = w
        }
        guard let name, word(i + 1) == "of", let arg = parseArg(i + 2) else { return nil }
        let core = "\(name)(\(arg.0))"
        return (coeff.isEmpty ? core : coeff + core, arg.1)
    }

    func parseFactor(_ i: Int) -> (String, Int)? {
        guard i < n else { return nil }
        if let d = parseDeriv(i) { return applyPowers(d.0, d.1) }
        if let s = parseSqrt(i) { return applyPowers(s.0, s.1) }
        if let f = parseFunc(i) { return applyPowers(f.0, f.1) }
        if let p = parsePower(i) { return p }
        if word(i) == "quantity", let inner = parseExpr(i + 1) {
            return applyPowers("(\(inner.0))", inner.1)
        }
        return nil
    }

    func canJuxtapose(_ j: Int) -> Bool {
        guard j > 0, let right = peek(j) else { return false }
        let left = toks[j - 1]
        if !left.punct.isEmpty { return false }
        if left.word.range(of: #"^\d+(\.\d+)?$"#, options: .regularExpression) != nil,
           startsFunction(j) || mathIsVar(right) || mathFuncs[right.word] != nil { return true }
        if mathIsVar(left), startsFunction(j) { return true }
        return false
    }

    func parseTerm(_ i: Int) -> (String, Int)? {
        guard let first = parseFactor(i) else { return nil }
        var latex = first.0
        var j = first.1
        var sawOp = false
        while j < n {
            if word(j) == "times" {
                guard let nxt = parseFactor(j + 1) else { break }
                latex = "\(latex) \\cdot \(nxt.0)"
                j = nxt.1
                sawOp = true
                continue
            }
            if !sawOp, let nxt = parseFactor(j), canJuxtapose(j) {
                if latex.last?.isNumber == true, nxt.0.first?.isLetter == true || nxt.0.hasPrefix("\\") {
                    latex = latex + nxt.0.replacingOccurrences(of: " ", with: "")
                } else {
                    latex = "\(latex) \(nxt.0)"
                }
                j = nxt.1
                continue
            }
            break
        }
        return (latex, j)
    }

    func parseExpr(_ i: Int) -> (String, Int)? {
        guard let first = parseTerm(i) else { return nil }
        var latex = first.0
        var j = first.1
        while j < n, ["plus", "minus", "equals"].contains(word(j)) {
            let op = ["plus": "+", "minus": "-", "equals": "="][word(j)]!
            guard let nxt = parseTerm(j + 1) else { break }
            latex = "\(latex) \(op) \(nxt.0)"
            j = nxt.1
        }
        if j < n, ["over", "divided"].contains(word(j)) {
            var k0 = j + 1
            if word(j) == "divided" {
                guard word(k0) == "by" else { return (latex, j) }
                k0 += 1
            }
            if let nxt = parseFactor(k0) {
                latex = "\\frac{\(latex)}{\(nxt.0)}"
                j = nxt.1
            }
        }
        return (latex, j)
    }

    func parseLimit(_ i: Int) -> (String, Int)? {
        var j = i
        if word(j) == "the" { j += 1 }
        guard word(j) == "limit" else { return nil }
        j += 1
        if word(j) == "as" { j += 1 }
        guard let variable = parseDelta(j) ?? parseAtom(j) else { return nil }
        j = variable.1
        if word(j) == "goes", word(j + 1) == "to" { j += 2 }
        else if word(j) == "to" { j += 1 }
        else { return nil }
        let dest: (String, Int)
        if let atom = parseAtom(j) { dest = atom }
        else if word(j) == "infinity" { dest = ("\\infty", j + 1) }
        else { return nil }
        return ("\\lim_{\(variable.0) \\to \(dest.0)}", dest.1)
    }
}

private func mathEnough(_ toks: [MathTok], _ start: Int, _ end: Int, _ latex: String) -> Bool {
    guard end > start else { return false }
    let words = (start..<end).map { toks[$0].word }
    let n = end - start
    let markers: Set<String> = [
        "squared", "cubed", "plus", "minus", "times", "over", "equals", "divided",
        "root", "square", "cube", "sine", "cosine", "tangent", "sin", "cos", "tan",
        "log", "ln", "delta", "limit", "derivative", "dx", "of", "to",
    ]
    if n == 1 {
        let w = words[0]
        if mathEnglishLetters.contains(w) || mathStop.contains(w) { return false }
        if w.range(of: #"^\d+(\.\d+)?[A-Za-z]$"#, options: .regularExpression) != nil { return true }
        if mathGreek[w] != nil || mathFuncs[w] != nil { return true }
        if mathIsLetter(w), !mathEnglishLetters.contains(w) { return true }
        return false
    }
    if words.contains(where: { markers.contains($0) || mathFuncs[$0] != nil || mathGreek[$0] != nil }) {
        return true
    }
    if latex.contains("\\frac") || latex.contains("\\sqrt") || latex.contains("\\Delta") || latex.contains("^") {
        return true
    }
    if latex.contains("(") { return true }
    return n >= 2
}

/// Spoken turn → the same line with formulas as $LaTeX$, plus the word spans they replace.
func convertSpokenMath(_ text: String) -> SpokenMath {
    let toks = mathTokenize(text)
    let p = MathParser(toks)
    var spans: [MathSpan] = []
    var i = 0
    while i < toks.count {
        let w = toks[i].word
        let startOk = !mathStop.contains(w) || ["square", "the", "d", "limit"].contains(w) || mathFuncs[w] != nil
        var parsed: (String, Int)?
        if startOk { parsed = p.parseLimit(i) ?? p.parseExpr(i) }
        if let parsed, mathEnough(toks, i, parsed.1, parsed.0), parsed.1 > i {
            spans.append(MathSpan(from: i, to: parsed.1, latex: parsed.0))
            i = parsed.1
            continue
        }
        i += 1
    }
    guard !spans.isEmpty else { return SpokenMath(text: text, spans: []) }
    var pieces: [String] = []
    i = 0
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

private let mathSuperscripts: [Character: Character] = [
    "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴",
    "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
    "+": "⁺", "-": "⁻", "n": "ⁿ", "i": "ⁱ",
]
private let mathSubscripts: [Character: Character] = [
    "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄",
    "5": "₅", "6": "₆", "7": "₇", "8": "₈", "9": "₉",
    "+": "₊", "-": "₋", "n": "ₙ", "i": "ᵢ", "x": "ₓ",
]
private let mathSymbols: [String: String] = [
    "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε",
    "theta": "θ", "lambda": "λ", "mu": "μ", "pi": "π", "sigma": "σ",
    "phi": "φ", "psi": "ψ", "omega": "ω", "rho": "ρ", "tau": "τ",
    "eta": "η", "kappa": "κ", "nu": "ν", "Delta": "Δ", "Sigma": "Σ",
    "Omega": "Ω", "infty": "∞", "cdot": "·", "times": "×", "pm": "±",
    "to": "→", "rightarrow": "→", "leftarrow": "←", "leq": "≤", "geq": "≥",
    "neq": "≠", "approx": "≈", "partial": "∂", "nabla": "∇",
    "sin": "sin", "cos": "cos", "tan": "tan", "sec": "sec", "csc": "csc",
    "cot": "cot", "arcsin": "arcsin", "arccos": "arccos", "arctan": "arctan",
    "log": "log", "ln": "ln", "exp": "exp", "lim": "lim", "max": "max", "min": "min",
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
}

private func latexGroup(_ c: inout LatexCursor) -> String {
    c.skipSpaces()
    guard let ch = c.peek() else { return "" }
    if ch == "{" {
        _ = c.next()
        var depth = 1
        var inner = ""
        while let n = c.next() {
            if n == "{" { depth += 1; inner.append(n) }
            else if n == "}" {
                depth -= 1
                if depth == 0 { break }
                inner.append(n)
            } else { inner.append(n) }
        }
        return renderLatex(inner)
    }
    if ch == "\\" {
        return latexCommand(&c)
    }
    _ = c.next()
    return String(ch)
}

private func latexCommand(_ c: inout LatexCursor) -> String {
    guard c.peek() == "\\" else { return "" }
    _ = c.next()
    var name = ""
    while let ch = c.peek(), ch.isLetter { name.append(ch); _ = c.next() }
    if name.isEmpty, let ch = c.next() { return String(ch) }
    if name == "frac" {
        let a = latexGroup(&c)
        let b = latexGroup(&c)
        let simple = { (s: String) in s.count <= 3 && !s.contains("/") && !s.contains(" ") }
        if simple(a) && simple(b) { return "\(a)/\(b)" }
        return "(\(a))/(\(b))"
    }
    if name == "sqrt" {
        c.skipSpaces()
        var root = ""
        if c.peek() == "[" {
            _ = c.next()
            while let ch = c.next(), ch != "]" { root.append(ch) }
        }
        let body = latexGroup(&c)
        if root == "3" { return body.count <= 2 ? "∛\(body)" : "∛(\(body))" }
        return body.count <= 2 ? "√\(body)" : "√(\(body))"
    }
    if name == "left" || name == "right" {
        c.skipSpaces()
        if let ch = c.next() { return ch == "." ? "" : String(ch) }
        return ""
    }
    if ["mathrm", "mathbf", "mathit", "text", "operatorname"].contains(name) {
        return latexGroup(&c)
    }
    if let sym = mathSymbols[name] {
        if ["sin", "cos", "tan", "sec", "csc", "cot", "arcsin", "arccos", "arctan",
            "log", "ln", "exp", "lim", "max", "min"].contains(name) {
            c.skipSpaces()
            if c.peek() == "(" || c.peek() == "{" || c.peek() == "\\" {
                return sym
            }
            return sym
        }
        return sym
    }
    return name
}

private func applyScript(_ body: String, _ script: String, superscript: Bool) -> String {
    let table = superscript ? mathSuperscripts : mathSubscripts
    if script.allSatisfy({ table[$0] != nil }) {
        return body + String(script.map { table[$0]! })
    }
    if !superscript, body == "lim" { return "lim \(script)" }
    return superscript ? "\(body)^(\(script))" : "\(body)_(\(script))"
}

/// One LaTeX formula, without dollar signs, as readable notation.
func renderLatex(_ latex: String) -> String {
    var c = LatexCursor(latex)
    var out = ""
    while !c.done {
        guard let ch = c.peek() else { break }
        if ch.isWhitespace {
            _ = c.next()
            if !out.hasSuffix(" ") { out.append(" ") }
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
            var atom = ""
            while let last = out.last, last.isLetter || last.isNumber || "αβγδεθλμπσφψωΔ√)".contains(last) {
                atom.insert(last, at: atom.startIndex)
                out.removeLast()
            }
            if atom.isEmpty { atom = "" }
            out += applyScript(atom, script, superscript: ch == "^")
            continue
        }
        if ch == "{" || ch == "}" {
            _ = c.next()
            continue
        }
        _ = c.next()
        out.append(ch)
    }
    var cleaned = out.replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespaces)
    cleaned = cleaned.replacingOccurrences(of: #"([α-ωΑ-ΩΔ]) ([A-Za-z])"#, with: "$1$2", options: .regularExpression)
    return cleaned
}

/// Replace `$...$` with readable notation. Dollar signs never remain.
func renderMathInText(_ text: String) -> String {
    var out = ""
    var i = text.startIndex
    while i < text.endIndex {
        if text[i] == "$" {
            let after = text.index(after: i)
            if after < text.endIndex, let close = text[after...].firstIndex(of: "$") {
                let latex = String(text[after..<close])
                out += renderLatex(latex)
                i = text.index(after: close)
                continue
            }
        }
        out.append(text[i])
        i = text.index(after: i)
    }
    return out
}

/// `$...$` rendered in italic, the rest in the surrounding body attributes.
func appendRenderedMath(_ out: NSMutableAttributedString, _ text: String,
                        body: [NSAttributedString.Key: Any],
                        math: [NSAttributedString.Key: Any]) {
    var i = text.startIndex
    var plain = ""
    func flushPlain() {
        if !plain.isEmpty {
            out.append(NSAttributedString(string: plain, attributes: body))
            plain = ""
        }
    }
    while i < text.endIndex {
        if text[i] == "$" {
            let after = text.index(after: i)
            if after < text.endIndex, let close = text[after...].firstIndex(of: "$") {
                flushPlain()
                let latex = String(text[after..<close])
                out.append(NSAttributedString(string: renderLatex(latex), attributes: math))
                i = text.index(after: close)
                continue
            }
        }
        plain.append(text[i])
        i = text.index(after: i)
    }
    flushPlain()
}

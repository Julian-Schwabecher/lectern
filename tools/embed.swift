// On-device sentence embeddings (NaturalLanguage). Stdin is JSON {"texts": ["…"]};
// stdout is {"vectors": [[…], null, …]} with each vector L2-normalised, or null when
// the text has nothing the embedder knows. Used to sort a recording into a class.
import Foundation
import NaturalLanguage

let embedding = NLEmbedding.sentenceEmbedding(for: .english)

func chunks(_ text: String) -> [String] {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return [] }
    var parts: [String] = []
    var sentence = ""
    for ch in trimmed {
        sentence.append(ch)
        if ".?!".contains(ch) || sentence.count >= 240 {
            let bit = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
            if bit.count >= 12 { parts.append(bit) }
            sentence = ""
        }
    }
    let tail = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
    if tail.count >= 12 { parts.append(tail) }
    if parts.isEmpty { parts = [trimmed] }
    return parts
}

func vector(_ text: String) -> [Double]? {
    guard let embedding else { return nil }
    let dim = embedding.dimension
    var sum = [Double](repeating: 0, count: dim)
    var n = 0
    for bit in chunks(text) {
        guard let v = embedding.vector(for: bit), v.count == dim else { continue }
        for i in 0..<dim { sum[i] += v[i] }
        n += 1
    }
    guard n > 0 else { return nil }
    var norm = 0.0
    for x in sum { norm += x * x }
    norm = sqrt(norm)
    guard norm > 0 else { return nil }
    return sum.map { $0 / norm }
}

let data = FileHandle.standardInput.readDataToEndOfFile()
let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
let texts = obj?["texts"] as? [String] ?? []
let vectors: [Any] = texts.map { vector($0) as Any? ?? NSNull() }
let out = try JSONSerialization.data(withJSONObject: ["vectors": vectors])
FileHandle.standardOutput.write(out)
FileHandle.standardOutput.write(Data("\n".utf8))

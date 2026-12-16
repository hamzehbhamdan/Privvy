import CreateML
import Foundation
import NaturalLanguage

/// Token-labelled questions for the word tagger. Every detail in a template is a slot, so filling one also tells which
/// characters name which detail. Labels: PERIOD (the whole period/span/window phrase), MONTH, DAYS, COUNT, AMOUNT,
/// STORE, CATEGORY, BILL, ACCOUNT; everything else (template words, prefix, suffix) is O.
struct TaggedSentence: Codable, Sendable {
    var tokens: [String]
    var labels: [String]
    var family: String? = nil
}

extension Generator {
    static let slotLabels: [String: String] = [
        "period": "PERIOD", "span": "PERIOD", "window": "PERIOD",
        "month": "MONTH", "days": "DAYS", "n": "COUNT", "amount": "AMOUNT",
        "store": "STORE", "category": "CATEGORY", "bill": "BILL", "account": "ACCOUNT",
    ]

    /// Like `fill`, but returns text pieces with the label of the outermost slot that produced each (O for plain words).
    /// A value that holds slots of its own (a period phrase "in {month}") is one piece under the outer label.
    mutating func fillSegments(_ text: String) -> [(text: String, label: String)]? {
        var segs: [(text: String, label: String)] = []
        var used: [String: String] = [:]
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            if open > rest.startIndex { segs.append((String(rest[..<open]), "O")) }
            let name = String(rest[rest.index(after: open)..<close])
            let base = name.hasSuffix("2") ? String(name.dropLast()) : name
            guard let pool = pools[base], !pool.isEmpty else { return nil }
            var value = pool.randomElement(using: &rng)!
            if name.hasSuffix("2"), let first = used[base], pool.count > 1 {
                while value.lowercased() == first.lowercased() { value = pool.randomElement(using: &rng)! }
            }
            used[base] = value
            if value.contains("{") { guard let inner = fillSegments(value) else { return nil }; value = inner.map(\.text).joined() }
            segs.append((value, Self.slotLabels[base] ?? "O"))
            rest = rest[rest.index(after: close)...]
        }
        if !rest.isEmpty { segs.append((String(rest), "O")) }
        if let prefix = pools["prefix"], !prefix.isEmpty, Double.random(in: 0..<1, using: &rng) < 0.15 {
            segs.insert((prefix.randomElement(using: &rng)! + " ", "O"), at: 0)
        }
        if let suffix = pools["suffix"], !suffix.isEmpty, Double.random(in: 0..<1, using: &rng) < 0.1 {
            segs.append((" " + suffix.randomElement(using: &rng)!, "O"))
        }
        return segs
    }

    /// Word tokens (NLTokenizer .word) of the sentence, each with the label of the span it starts in (a token that
    /// touches a labelled span takes that label).
    static func tag(_ segs: [(text: String, label: String)]) -> (tokens: [String], labels: [String]) {
        var sentence = "", charLabels: [String] = []
        for s in segs { sentence += s.text; charLabels += Array(repeating: s.label, count: s.text.count) }
        // Character offsets, not UTF-16: pieces are plain text, but keep it exact.
        let chars = Array(sentence)
        let tok = NLTokenizer(unit: .word)
        tok.string = sentence
        var tokens: [String] = [], labels: [String] = []
        tok.enumerateTokens(in: sentence.startIndex..<sentence.endIndex) { r, _ in
            let a = sentence.distance(from: sentence.startIndex, to: r.lowerBound)
            let b = sentence.distance(from: sentence.startIndex, to: r.upperBound)
            let ls = charLabels[a..<min(b, charLabels.count)]
            tokens.append(String(chars[a..<b]))
            labels.append(ls.first { $0 != "O" } ?? "O")
            return true
        }
        return (tokens, labels)
    }

    /// Up to `per` different tagged questions from one template. Noise per token: lowercase half the time, one typo
    /// (drop, swap or double a letter in a word of 4+ letters) about 15% of the time.
    mutating func expandTagged(_ t: Template, per: Int) -> [TaggedSentence] {
        var seen = Set<String>()
        var out: [TaggedSentence] = []
        for _ in 0..<(per * 3) where out.count < per {
            guard let segs = fillSegments(t.text) else { return [] }
            var (tokens, labels) = Self.tag(segs)
            if tokens.isEmpty { continue }
            if Double.random(in: 0..<1, using: &rng) < 0.5 { tokens = tokens.map { $0.lowercased() } }
            if Double.random(in: 0..<1, using: &rng) < 0.15 {
                let long = tokens.indices.filter { tokens[$0].count >= 4 && tokens[$0].allSatisfy(\.isLetter) }
                if let i = long.randomElement(using: &rng) {
                    var c = Array(tokens[i])
                    let j = Int.random(in: 1..<(c.count - 1), using: &rng)
                    switch Int.random(in: 0..<3, using: &rng) {
                    case 0: c.remove(at: j)
                    case 1: c.swapAt(j, j + 1 < c.count ? j + 1 : j - 1)
                    default: c.insert(c[j], at: j)
                    }
                    tokens[i] = String(c)
                }
            }
            labels = labels.map { $0 }
            if seen.insert(tokens.joined(separator: " ")).inserted {
                out.append(TaggedSentence(tokens: tokens, labels: labels, family: t.family))
            }
        }
        return out
    }
}

enum TaggerTool {
    static func train(_ train: [TaggedSentence], algorithm: String) throws -> MLWordTagger {
        let algo: MLWordTagger.ModelAlgorithmType = algorithm == "bert" ? .transferLearning(.bertEmbedding, revision: 1) : .crf(revision: 1)
        let params = MLWordTagger.ModelParameters(validation: .none, algorithm: algo, language: .english)
        return try MLWordTagger(trainingData: train.map { (tokens: $0.tokens, labels: $0.labels) }, parameters: params)
    }

    /// Spans of non-O labels as (label, first, last) runs.
    static func spans(_ labels: [String]) -> [String] {
        var out: [String] = [], i = 0
        while i < labels.count {
            if labels[i] == "O" { i += 1; continue }
            var j = i
            while j + 1 < labels.count, labels[j + 1] == labels[i] { j += 1 }
            out.append("\(labels[i]):\(i)-\(j)"); i = j + 1
        }
        return out
    }

    static func score(_ model: NLModel, _ dev: [TaggedSentence]) -> String {
        var tokenRight = 0, tokenTotal = 0, exact = 0
        var tp: [String: Int] = [:], fp: [String: Int] = [:], fn: [String: Int] = [:]
        var misses: [String] = []
        for s in dev {
            let pred = model.predictedLabels(forTokens: s.tokens) ?? Array(repeating: "O", count: s.tokens.count)
            for (g, p) in zip(s.labels, pred) {
                tokenTotal += 1
                if g == p { tokenRight += 1 }
                if g == p, g != "O" { tp[g, default: 0] += 1 }
                else {
                    if p != "O" { fp[p, default: 0] += 1 }
                    if g != "O" { fn[g, default: 0] += 1 }
                }
            }
            if spans(s.labels) == spans(pred) { exact += 1 }
            else if misses.count < 200 {
                misses.append("\(s.family ?? "")\t" + zip(s.tokens, zip(s.labels, pred)).map { $0.1.0 == $0.1.1 ? $0.0 : "\($0.0)[\($0.1.0)->\($0.1.1)]" }.joined(separator: " "))
            }
        }
        var report = "dev: \(dev.count) sentences, \(tokenTotal) tokens\n"
        report += "token accuracy \(Trainer.pct(tokenRight, tokenTotal))\n"
        report += "label        precision  recall  F1     support\n"
        for l in Generator.slotLabels.values.sorted().reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } } {
            let t = Double(tp[l] ?? 0), f = Double(fp[l] ?? 0), n = Double(fn[l] ?? 0)
            let p = t + f > 0 ? t / (t + f) : 0, r = t + n > 0 ? t / (t + n) : 0
            let f1 = p + r > 0 ? 2 * p * r / (p + r) : 0
            report += l.padding(toLength: 12, withPad: " ", startingAt: 0)
                + String(format: " %.3f      %.3f   %.3f  %d\n", p, r, f1, Int(t + n))
        }
        report += "sentences with every span exactly right: \(exact)/\(dev.count) (\(Trainer.pct(exact, dev.count)))\n"
        lastMisses = misses
        return report
    }
    nonisolated(unsafe) static var lastMisses: [String] = []
}

import CreateML
import Foundation
import NaturalLanguage

/// Trains the type classifier with Create ML and scores it on the held-out templates. Everything stays on this Mac:
/// the BERT embeddings are the OS's own assets.
enum Trainer {
    static func train(_ examples: [Example], algorithm: String) throws -> MLTextClassifier {
        var data: [String: [String]] = [:]
        for e in examples { data[e.kind, default: []].append(e.text) }
        let algo: MLTextClassifier.ModelAlgorithmType = switch algorithm {
        case "maxent": .maxEnt(revision: 1)
        case "static": .transferLearning(.staticEmbedding, revision: 1)
        case "dynamic": .transferLearning(.dynamicEmbedding, revision: 1)
        case "elmo": .transferLearning(.elmoEmbedding, revision: 1)
        default: .transferLearning(.bertEmbedding, revision: 1)
        }
        let params = MLTextClassifier.ModelParameters(validation: MLTextClassifier.ModelParameters.ValidationData.none, algorithm: algo, language: .english)
        return try MLTextClassifier(trainingData: data, parameters: params)
    }

    struct Scored {
        var kind: String
        var top: String
        var confidence: Double
        var text: String
        var family: String
    }

    static func score(_ model: NLModel, _ examples: [Example]) -> [Scored] {
        examples.map { e in
            let h = model.predictedLabelHypotheses(for: e.text, maximumCount: 1)
            let best = h.max { $0.value < $1.value }
            return Scored(kind: e.kind, top: best?.key ?? "none", confidence: best?.value ?? 0, text: e.text, family: e.family)
        }
    }

    /// Top-1 right, the most confused pairs, and right of shown at each confidence cutoff. Returns the lowest cutoff
    /// whose right of shown reaches `target` on these examples (nil when none does).
    static func report(_ s: [Scored], target: Double) -> Double? {
        let right = s.filter { $0.kind == $0.top }.count
        print("dev: \(s.count) questions, top-1 right \(right) (\(pct(right, s.count)))")
        var pairs: [String: Int] = [:]
        for x in s where x.kind != x.top { pairs["\(x.kind) -> \(x.top)", default: 0] += 1 }
        for (p, n) in pairs.sorted(by: { $0.value > $1.value }).prefix(12) { print("  \(n)  \(p)") }
        print("cutoff  shown  right of shown")
        var chosen: Double?
        for c in (0...19).map({ Double($0) / 20 }) + [0.97, 0.98, 0.99] {
            let shown = s.filter { $0.confidence >= c && $0.top != "none" }
            let ok = shown.filter { $0.kind == $0.top }.count
            print(String(format: "  %.2f  %@  %@", c, pct(shown.count, s.count), pct(ok, shown.count)))
            if chosen == nil, !shown.isEmpty, Double(ok) / Double(shown.count) >= target { chosen = c }
        }
        return chosen
    }

    /// The misses, one per line (`family, labelled, picked, confidence, text`), worst template first.
    static func misses(_ s: [Scored]) -> String {
        let wrong = s.filter { $0.kind != $0.top }
        let byFamily = Dictionary(grouping: wrong, by: \.family)
        return byFamily.sorted { $0.value.count > $1.value.count }.flatMap { _, xs in
            xs.map { "\($0.family)\t\($0.kind)\t\($0.top)\t\(String(format: "%.2f", $0.confidence))\t\($0.text)" }
        }.joined(separator: "\n") + "\n"
    }

    static func pct(_ a: Int, _ b: Int) -> String { b == 0 ? "-" : String(format: "%.1f%%", 100 * Double(a) / Double(b)) }
}

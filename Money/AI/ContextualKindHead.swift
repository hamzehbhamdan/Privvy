import Foundation
import NaturalLanguage
import MoneyCore

/// A second type classifier (`KindClassifier`) for typed Ask: the OS's contextual embedding (NLContextualEmbedding, the
/// BERT-style model the system keeps on device) averaged over the question's tokens, then a small softmax layer that
/// tools/kind-classifier trains on this Mac's synthetic data (`head --save`, a JSON file of 37 x 512 weights). It
/// reads the question as typed. Unused by the app; the Ask eval harness loads it to average with the Create ML model.
///
/// It never asks for the embedding's assets: when they aren't on the device it returns nothing, which callers treat as
/// "no guess" (requesting them would be a download).
final class ContextualKindHead: KindClassifier, @unchecked Sendable {
    struct Weights: Codable {
        var classes: [String]
        var dim: Int
        var mean: [Float]
        var std: [Float]
        /// dim x classes, row after row.
        var w: [Float]
        var b: [Float]
    }

    private let weights: Weights
    private let embedding: NLContextualEmbedding
    /// One question at a time: the embedding isn't documented as safe across threads.
    private let lock = NSLock()

    init?(weightsAt url: URL) {
        guard let data = try? Data(contentsOf: url), let w = try? JSONDecoder().decode(Weights.self, from: data),
              w.w.count == w.dim * w.classes.count, w.b.count == w.classes.count,
              let e = NLContextualEmbedding(language: .english), e.hasAvailableAssets, e.dimension == w.dim,
              (try? e.load()) != nil else { return nil }
        weights = w
        embedding = e
    }

    func kinds(of question: String) async -> [KindGuess] {
        guard let v = lock.withLock({ vector(question) }) else { return [] }
        let k = weights.classes.count, d = weights.dim
        var logits = weights.b
        for j in 0..<d {
            let z = (v[j] - weights.mean[j]) / weights.std[j]
            if z == 0 { continue }
            for c in 0..<k { logits[c] += z * weights.w[j * k + c] }
        }
        let top = logits.max() ?? 0
        let e = logits.map { Foundation.exp($0 - top) }
        let s = e.reduce(0, +)
        return zip(weights.classes, e).map { KindGuess(id: $0.0, confidence: Double($0.1 / s)) }
            .sorted { $0.confidence > $1.confidence }
    }

    /// The token vectors' mean, as the tool computes it when training.
    private func vector(_ text: String) -> [Float]? {
        guard let r = try? embedding.embeddingResult(for: text, language: .english) else { return nil }
        var sum = [Double](repeating: 0, count: embedding.dimension)
        var n = 0
        r.enumerateTokenVectors(in: text.startIndex..<text.endIndex) { v, _ in
            for j in 0..<min(v.count, sum.count) { sum[j] += v[j] }
            n += 1
            return true
        }
        return sum.map { Float($0 / Double(max(n, 1))) }
    }
}

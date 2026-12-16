import Accelerate
import CoreML
import Foundation
import NaturalLanguage

/// Overnight experiment tooling: score any model on any labelled set, embed text with the OS's own embeddings (cached
/// on disk), and train small heads (softmax regression, k nearest neighbours, nearest centroid) on those vectors. Every
/// scorer writes the same prediction lines, so `analyze.py` can compare and combine them.
enum Experiments {
    /// How many labels each prediction line keeps (`--top`).
    nonisolated(unsafe) static var topN = 5

    /// One labelled question: a natural dev question or a generated one.
    struct Item: Codable {
        var id: String
        var text: String
        var kind: String
        var also: [String] = []
        var outside: Bool = false
    }

    struct Label: Codable {
        var label: String
        var p: Double
    }

    /// One prediction line: the item's labels and the model's labels, best first.
    struct Pred: Codable {
        var id: String
        var kind: String
        var also: [String]
        var outside: Bool
        var top: [Label]
    }

    /// Items from a file: `[Item]` (natural dev sets, converted) or `[Example]` (generated questions; the id is the
    /// template family).
    static func items(_ url: URL) throws -> [Item] {
        let data = try Data(contentsOf: url)
        if let items = try? JSONDecoder().decode([Item].self, from: data) { return items }
        let examples = try JSONDecoder().decode([Example].self, from: data)
        return examples.enumerated().map { Item(id: "\($0.element.family)#\($0.offset)", text: $0.element.text, kind: $0.element.kind) }
    }

    static func write(_ preds: [Pred], to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let lines = try preds.map { String(decoding: try enc.encode($0), as: UTF8.self) }
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    static func score(_ model: NLModel, _ items: [Item]) -> [Pred] {
        items.map { it in
            let h = model.predictedLabelHypotheses(for: it.text, maximumCount: 40).sorted { $0.value > $1.value }
            return Pred(id: it.id, kind: it.kind, also: it.also, outside: it.outside,
                        top: h.prefix(topN).map { Label(label: $0.key, p: $0.value) })
        }
    }

    // MARK: Embeddings

    enum Embedding: String {
        /// NLContextualEmbedding (the OS's BERT-style model), token vectors averaged.
        case contextual
        /// NLContextualEmbedding, token vectors averaged and their maximum, side by side.
        case contextualMax
        /// NLEmbedding.sentenceEmbedding.
        case sentence
        /// contextual and sentence side by side.
        case both
    }

    /// Vectors per text, kept in one binary file per embedding so each text is embedded once across all experiments.
    final class Cache {
        let url: URL
        var vectors: [String: [Float]] = [:]
        var dirty = false
        init(_ url: URL) {
            self.url = url
            guard let data = try? Data(contentsOf: url) else { return }
            var i = 0
            func u32() -> Int {
                let v = data.subdata(in: i..<i + 4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
                i += 4
                return Int(v)
            }
            let count = u32(), dim = u32()
            for _ in 0..<count {
                let len = u32()
                let text = String(decoding: data.subdata(in: i..<i + len), as: UTF8.self)
                i += len
                let v: [Float] = data.subdata(in: i..<i + dim * 4).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                i += dim * 4
                vectors[text] = v
            }
        }
        func save() throws {
            guard dirty, let dim = vectors.first?.value.count else { return }
            var data = Data()
            func put(_ v: Int) { var x = UInt32(v); data.append(Data(bytes: &x, count: 4)) }
            put(vectors.count); put(dim)
            for (text, v) in vectors {
                let bytes = Data(text.utf8)
                put(bytes.count)
                data.append(bytes)
                v.withUnsafeBufferPointer { data.append(Data(buffer: $0)) }
            }
            try data.write(to: url)
            dirty = false
        }
    }

    final class Embedder {
        let kind: Embedding
        let contextual: NLContextualEmbedding?
        let sentence: NLEmbedding?
        let cache: Cache

        init(_ kind: Embedding, cacheDir: URL) throws {
            self.kind = kind
            try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
            cache = Cache(cacheDir.appendingPathComponent("\(kind.rawValue).bin"))
            if kind != .sentence {
                guard let c = NLContextualEmbedding(language: .english), c.hasAvailableAssets else {
                    throw ToolError("the contextual embedding's assets aren't on this Mac (requesting them is a download)")
                }
                try c.load()
                contextual = c
            } else { contextual = nil }
            sentence = kind == .sentence || kind == .both ? NLEmbedding.sentenceEmbedding(for: .english) : nil
        }

        private func contextualVector(_ text: String, max: Bool) throws -> [Float] {
            guard let c = contextual else { return [] }
            let r = try c.embeddingResult(for: text, language: .english)
            var sum = [Double](repeating: 0, count: c.dimension), mx = [Double](repeating: -.infinity, count: c.dimension)
            var n = 0
            r.enumerateTokenVectors(in: text.startIndex..<text.endIndex) { v, _ in
                for j in 0..<v.count { sum[j] += v[j]; if v[j] > mx[j] { mx[j] = v[j] } }
                n += 1
                return true
            }
            let mean = sum.map { Float($0 / Double(Swift.max(n, 1))) }
            return max ? mean + mx.map { Float($0.isFinite ? $0 : 0) } : mean
        }

        func vector(_ text: String) throws -> [Float] {
            if let v = cache.vectors[text] { return v }
            let v: [Float]
            switch kind {
            case .contextual: v = try contextualVector(text, max: false)
            case .contextualMax: v = try contextualVector(text, max: true)
            case .sentence: v = (sentence?.vector(for: text) ?? [Double](repeating: 0, count: 512)).map(Float.init)
            case .both:
                v = try contextualVector(text, max: false) + (sentence?.vector(for: text) ?? [Double](repeating: 0, count: 512)).map(Float.init)
            }
            cache.vectors[text] = v
            cache.dirty = true
            return v
        }

        /// Vectors for many texts, row after row; saves the cache when new texts were embedded.
        func matrix(_ texts: [String]) throws -> (x: [Float], dim: Int) {
            var x: [Float] = []
            var dim = 0
            var fresh = 0
            for (i, t) in texts.enumerated() {
                let had = cache.vectors[t] != nil
                let v = try vector(t)
                if !had { fresh += 1 }
                dim = v.count
                x += v
                if fresh > 0, fresh % 25000 == 0, !had { try cache.save(); print("  embedded \(fresh) new (\(i + 1)/\(texts.count))") }
            }
            try cache.save()
            return (x, dim)
        }
    }

    // MARK: Heads

    /// Softmax regression over standardised vectors. Small enough to ship as a file (dim x classes floats).
    struct Head: Codable {
        var classes: [String]
        var dim: Int
        var mean: [Float]
        var std: [Float]
        var w: [Float]
        var b: [Float]

        func probabilities(_ x: [Float], rows m: Int) -> [[Float]] {
            var z = standardise(x, rows: m)
            var logits = [Float](repeating: 0, count: m * classes.count)
            cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, Int32(m), Int32(classes.count), Int32(dim), 1,
                        &z, Int32(dim), w, Int32(classes.count), 0, &logits, Int32(classes.count))
            let k = classes.count
            return (0..<m).map { i in
                var row = (0..<k).map { logits[i * k + $0] + b[$0] }
                let mx = row.max() ?? 0
                row = row.map { exp($0 - mx) }
                let s = row.reduce(0, +)
                return row.map { $0 / s }
            }
        }

        func standardise(_ x: [Float], rows m: Int) -> [Float] {
            var z = x
            for i in 0..<m { for j in 0..<dim { z[i * dim + j] = (x[i * dim + j] - mean[j]) / std[j] } }
            return z
        }
    }

    /// Full-batch Adam on softmax regression with L2. `weights` per class (balance) or nil.
    static func trainHead(x: [Float], rows n: Int, dim d: Int, labels: [Int], classes: [String], l2: Float,
                          iterations: Int, rate: Float, weights: [Float]?) -> Head {
        let k = classes.count
        var mean = [Float](repeating: 0, count: d), std = [Float](repeating: 0, count: d)
        for i in 0..<n { for j in 0..<d { mean[j] += x[i * d + j] } }
        mean = mean.map { $0 / Float(n) }
        for i in 0..<n { for j in 0..<d { let v = x[i * d + j] - mean[j]; std[j] += v * v } }
        std = std.map { max(sqrt($0 / Float(n)), 1e-6) }
        var head = Head(classes: classes, dim: d, mean: mean, std: std, w: [Float](repeating: 0, count: d * k),
                        b: [Float](repeating: 0, count: k))
        var z = head.standardise(x, rows: n)
        var mW = [Float](repeating: 0, count: d * k), vW = mW, mB = [Float](repeating: 0, count: k), vB = mB
        var logits = [Float](repeating: 0, count: n * k), gW = [Float](repeating: 0, count: d * k)
        let rowWeight: [Float] = labels.map { weights?[$0] ?? 1 }
        let total = rowWeight.reduce(0, +)
        for t in 1...iterations {
            cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, Int32(n), Int32(k), Int32(d), 1,
                        &z, Int32(d), head.w, Int32(k), 0, &logits, Int32(k))
            var gB = [Float](repeating: 0, count: k)
            for i in 0..<n {
                var mx: Float = -.infinity
                for c in 0..<k { logits[i * k + c] += head.b[c]; mx = max(mx, logits[i * k + c]) }
                var s: Float = 0
                for c in 0..<k { let e = exp(logits[i * k + c] - mx); logits[i * k + c] = e; s += e }
                for c in 0..<k {
                    var g = logits[i * k + c] / s
                    if c == labels[i] { g -= 1 }
                    g *= rowWeight[i] / total
                    logits[i * k + c] = g
                    gB[c] += g
                }
            }
            cblas_sgemm(CblasRowMajor, CblasTrans, CblasNoTrans, Int32(d), Int32(k), Int32(n), 1,
                        &z, Int32(d), logits, Int32(k), 0, &gW, Int32(k))
            let b1: Float = 0.9, b2: Float = 0.999, eps: Float = 1e-8
            let c1 = 1 - pow(b1, Float(t)), c2 = 1 - pow(b2, Float(t))
            for j in 0..<(d * k) {
                let g = gW[j] + l2 * head.w[j]
                mW[j] = b1 * mW[j] + (1 - b1) * g
                vW[j] = b2 * vW[j] + (1 - b2) * g * g
                head.w[j] -= rate * (mW[j] / c1) / (sqrt(vW[j] / c2) + eps)
            }
            for c in 0..<k {
                mB[c] = b1 * mB[c] + (1 - b1) * gB[c]
                vB[c] = b2 * vB[c] + (1 - b2) * gB[c] * gB[c]
                head.b[c] -= rate * (mB[c] / c1) / (sqrt(vB[c] / c2) + eps)
            }
        }
        return head
    }

    static func normalised(_ x: [Float], rows m: Int, dim d: Int) -> [Float] {
        var z = x
        for i in 0..<m {
            var s: Float = 0
            for j in 0..<d { s += x[i * d + j] * x[i * d + j] }
            let r = 1 / max(sqrt(s), 1e-6)
            for j in 0..<d { z[i * d + j] *= r }
        }
        return z
    }

    /// k nearest neighbours by cosine; each neighbour votes its similarity (sharpened by `power`).
    static func knn(train: [Float], rows n: Int, labels: [Int], query: [Float], rows m: Int, dim d: Int, k: Int,
                    classes: Int, power: Float) -> [[Float]] {
        var a = normalised(query, rows: m, dim: d), bmat = normalised(train, rows: n, dim: d)
        var sims = [Float](repeating: 0, count: m * n)
        cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans, Int32(m), Int32(n), Int32(d), 1, &a, Int32(d), &bmat, Int32(d), 0, &sims, Int32(n))
        return (0..<m).map { i in
            let row = Array(sims[(i * n)..<((i + 1) * n)])
            let best = row.indices.sorted { row[$0] > row[$1] }.prefix(k)
            var votes = [Float](repeating: 0, count: classes)
            for j in best { votes[labels[j]] += pow(max(row[j], 0), power) }
            let s = max(votes.reduce(0, +), 1e-9)
            return votes.map { $0 / s }
        }
    }

    /// Nearest class centroid by cosine, softmax over similarities at `temperature`.
    static func centroid(train: [Float], rows n: Int, labels: [Int], query: [Float], rows m: Int, dim d: Int,
                         classes k: Int, temperature: Float) -> [[Float]] {
        let tn = normalised(train, rows: n, dim: d)
        var cents = [Float](repeating: 0, count: k * d)
        for i in 0..<n { for j in 0..<d { cents[labels[i] * d + j] += tn[i * d + j] } }
        cents = normalised(cents, rows: k, dim: d)
        var q = normalised(query, rows: m, dim: d)
        var sims = [Float](repeating: 0, count: m * k)
        cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans, Int32(m), Int32(k), Int32(d), 1, &q, Int32(d), &cents, Int32(d), 0, &sims, Int32(k))
        return (0..<m).map { i in
            let row = (0..<k).map { exp(sims[i * k + $0] / temperature) }
            let s = row.reduce(0, +)
            return row.map { $0 / s }
        }
    }

    static func preds(_ items: [Item], _ probs: [[Float]], classes: [String]) -> [Pred] {
        zip(items, probs).map { it, p in
            let order = p.indices.sorted { p[$0] > p[$1] }.prefix(topN)
            return Pred(id: it.id, kind: it.kind, also: it.also, outside: it.outside,
                        top: order.map { Label(label: classes[$0], p: Double(p[$0])) })
        }
    }
}

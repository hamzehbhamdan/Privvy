import Accelerate
import Foundation
import NaturalLanguage

/// R, the strategies round's retrieval (tools/ask-eval/strategies/PLAN.md): every filled template question
/// (strategies/index/train.json, from `kind-classifier generate --per 2 --dev-share 0`) embedded with the OS's own
/// embeddings, and the nearest ones to a question by cosine. Two embeddings to compare: the contextual one averaged
/// over tokens (what the classifier's meaning part reads) and `NLEmbedding.sentenceEmbedding`. Vectors are cached in
/// one binary file per embedding next to the templates (git-ignored), so the 25k templates are embedded once. Each
/// dimension is standardized over the pool before cosine: averaged BERT vectors otherwise all sit near 0.95 apart.
final class StrategyIndex {
    enum Embedding: String { case contextual, sentence }

    struct Item: Codable { var text: String; var kind: String; var family: String }
    struct Hit: Codable { var text: String; var kind: String; var sim: Float }

    let embedding: Embedding
    let items: [Item]
    let dim: Int
    /// Unit rows, one per item.
    private let rows: [Float]
    /// Each dimension's mean and spread over the pool: vectors are standardized with them before the unit length.
    private var mean: [Float] = []
    private var std: [Float] = []
    private let contextual: NLContextualEmbedding?
    private let sentence: NLEmbedding?
    private let lock = NSLock()

    init(folder: URL, embedding: Embedding) throws {
        self.embedding = embedding
        items = try JSONDecoder().decode([Item].self, from: Data(contentsOf: folder.appendingPathComponent("train.json")))
        switch embedding {
        case .contextual:
            guard let c = NLContextualEmbedding(language: .english), c.hasAvailableAssets else {
                throw HarnessError("the contextual embedding's assets aren't on this Mac (asking for them is a download)")
            }
            try c.load()
            contextual = c
            sentence = nil
        case .sentence:
            guard let s = NLEmbedding.sentenceEmbedding(for: .english) else { throw HarnessError("no sentence embedding") }
            sentence = s
            contextual = nil
        }
        let cacheURL = folder.appendingPathComponent("\(embedding.rawValue).bin")
        var cache = Self.load(cacheURL)
        var fresh = 0
        let clock = ContinuousClock(), t0 = clock.now
        var raws: [[Float]] = []
        raws.reserveCapacity(items.count)
        for it in items {
            var v = cache[it.text]
            if v == nil {
                v = Self.raw(it.text, contextual, sentence)
                cache[it.text] = v
                fresh += 1
                if fresh % 5000 == 0 { print("  \(embedding.rawValue): embedded \(fresh) templates (\(clock.now - t0))"); fflush(stdout) }
            }
            raws.append(v ?? [])
        }
        if fresh > 0 { try Self.save(cache, to: cacheURL) }
        let d = raws.first { !$0.isEmpty }?.count ?? 0
        var mean = [Double](repeating: 0, count: d), sq = [Double](repeating: 0, count: d)
        var n = 0.0
        for v in raws where v.count == d {
            for j in 0..<d { mean[j] += Double(v[j]); sq[j] += Double(v[j]) * Double(v[j]) }
            n += 1
        }
        mean = mean.map { $0 / max(n, 1) }
        let std = (0..<d).map { j in Float(max((sq[j] / max(n, 1) - mean[j] * mean[j]).squareRoot(), 1e-6)) }
        let meanF = mean.map(Float.init)
        var m: [Float] = []
        m.reserveCapacity(items.count * d)
        for v in raws { m += Self.unit(v.count == d ? (0..<d).map { (v[$0] - meanF[$0]) / std[$0] } : [Float](repeating: 0, count: d)) }
        self.mean = meanF
        self.std = std
        dim = d
        rows = m
        guard rows.count == items.count * dim else { throw HarnessError("index: rows don't line up") }
        if fresh > 0 { print("index \(embedding.rawValue): \(items.count) templates, \(fresh) embedded in \(clock.now - t0)") }
    }

    /// The question's unit vector (nil when the embedding gives nothing).
    func vector(_ text: String) -> [Float]? {
        let v = lock.withLock { Self.raw(text, contextual, sentence) }
        guard let v, v.count == dim else { return nil }
        return Self.unit((0..<dim).map { (v[$0] - mean[$0]) / std[$0] })
    }

    /// The `k` nearest templates, most similar first.
    func nearest(_ v: [Float], k: Int) -> [Hit] {
        var sims = [Float](repeating: 0, count: items.count)
        rows.withUnsafeBufferPointer { m in
            v.withUnsafeBufferPointer { x in
                cblas_sgemv(CblasRowMajor, CblasNoTrans, Int32(items.count), Int32(dim), 1, m.baseAddress, Int32(dim),
                            x.baseAddress, 1, 0, &sims, 1)
            }
        }
        let top = sims.indices.sorted { sims[$0] > sims[$1] }.prefix(k)
        return top.map { Hit(text: items[$0].text, kind: items[$0].kind, sim: sims[$0]) }
    }

    static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var d: Float = 0
        vDSP_dotpr(a, 1, b, 1, &d, vDSP_Length(a.count))
        return d
    }

    // MARK: Embedding

    private static func raw(_ text: String, _ c: NLContextualEmbedding?, _ s: NLEmbedding?) -> [Float]? {
        if let s { return s.vector(for: text).map { $0.map(Float.init) } }
        guard let c, let r = try? c.embeddingResult(for: text, language: .english) else { return nil }
        var sum = [Double](repeating: 0, count: c.dimension)
        var n = 0
        r.enumerateTokenVectors(in: text.startIndex..<text.endIndex) { v, _ in
            for j in 0..<min(v.count, sum.count) { sum[j] += v[j] }
            n += 1
            return true
        }
        return n == 0 ? nil : sum.map { Float($0 / Double(n)) }
    }

    private static func unit(_ v: [Float]) -> [Float] {
        var norm: Float = 0
        vDSP_svesq(v, 1, &norm, vDSP_Length(v.count))
        norm = norm.squareRoot()
        return norm > 0 ? v.map { $0 / norm } : v
    }

    // MARK: Cache (count, dim, then per text: byte length, UTF-8, dim floats)

    private static func load(_ url: URL) -> [String: [Float]] {
        guard let data = try? Data(contentsOf: url), data.count >= 8 else { return [:] }
        var out: [String: [Float]] = [:]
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
            out[text] = data.subdata(in: i..<i + dim * 4).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            i += dim * 4
        }
        return out
    }

    private static func save(_ cache: [String: [Float]], to url: URL) throws {
        guard let dim = cache.first?.value.count else { return }
        var data = Data()
        func put(_ v: Int) { var x = UInt32(v); data.append(Data(bytes: &x, count: 4)) }
        let ok = cache.filter { $0.value.count == dim }
        put(ok.count); put(dim)
        for (text, v) in ok {
            let bytes = Data(text.utf8)
            put(bytes.count)
            data.append(bytes)
            v.withUnsafeBufferPointer { data.append(Data(buffer: $0)) }
        }
        try data.write(to: url)
    }
}

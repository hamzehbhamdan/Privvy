import Foundation
import NaturalLanguage
import MoneyCore

/// The typed Ask's type classifier (`KindClassifier`): the Create ML model tools/kind-classifier trains on this Mac's
/// synthetic data, run on device with NaturalLanguage. It sees only the typed words, never a figure, and keeps nothing.
/// Unused by the app until a version with it reaches 95% right of shown
/// (tools/kind-classifier/models/README.md); the Ask eval harness loads it today.
final class NLKindClassifier: KindClassifier, @unchecked Sendable {
    private let model: NLModel
    /// NLModel isn't documented as safe to use from several threads at once, so one question at a time.
    private let lock = NSLock()

    init(model: NLModel) { self.model = model }

    /// From a compiled model (`.mlmodelc`); nil when it can't be read.
    convenience init?(compiledAt url: URL) {
        guard let m = try? NLModel(contentsOf: url) else { return nil }
        self.init(model: m)
    }

    /// The model bundled with the app as KindClassifier.mlmodel (Xcode compiles it), or nil when there isn't one.
    static func bundled() -> NLKindClassifier? {
        Bundle.main.url(forResource: "KindClassifier", withExtension: "mlmodelc").flatMap { NLKindClassifier(compiledAt: $0) }
    }

    func kinds(of question: String) async -> [KindGuess] {
        let hypotheses = lock.withLock { model.predictedLabelHypotheses(for: question, maximumCount: 3) }
        return hypotheses.map { KindGuess(id: $0.key, confidence: $0.value) }.sorted { $0.confidence > $1.confidence }
    }
}

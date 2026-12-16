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

    /// How many types to return: 3 for the app; every type when averaged with another classifier.
    private let count: Int

    init(model: NLModel, count: Int = 3) {
        self.model = model
        self.count = count
    }

    /// From a compiled model (`.mlmodelc`); nil when it can't be read.
    convenience init?(compiledAt url: URL, count: Int = 3) {
        guard let m = try? NLModel(contentsOf: url) else { return nil }
        self.init(model: m, count: count)
    }

    /// The model bundled with the app as KindClassifier.mlmodel (Xcode compiles it), or nil when there isn't one.
    static func bundled() -> NLKindClassifier? {
        Bundle.main.url(forResource: "KindClassifier", withExtension: "mlmodelc").flatMap { NLKindClassifier(compiledAt: $0) }
    }

    func kinds(of question: String) async -> [KindGuess] {
        let hypotheses = lock.withLock { model.predictedLabelHypotheses(for: question, maximumCount: count) }
        return hypotheses.map { KindGuess(id: $0.key, confidence: $0.value) }.sorted { $0.confidence > $1.confidence }
    }
}

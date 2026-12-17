import CoreML
import Foundation
import NaturalLanguage

/// T, the strategies round's tagger (tools/kind-classifier `tagger`, models/tagger-v1.mlmodel): which words of a
/// question name a period, a store, a category, a bill, an account, an amount, a month or a count. Its tokens are
/// `NLTokenizer(unit: .word)`'s, as in training.
final class StrategyTagger: @unchecked Sendable {
    struct Span { var label: String; var text: String }
    private let model: NLModel
    private let lock = NSLock()

    init(modelAt url: URL) async throws {
        let compiled = url.pathExtension == "mlmodel" ? try await MLModel.compileModel(at: url) : url
        model = try NLModel(contentsOf: compiled)
    }

    func spans(_ text: String) -> [Span] {
        let tok = NLTokenizer(unit: .word)
        tok.string = text
        let tokens = tok.tokens(for: text.startIndex..<text.endIndex).map { String(text[$0]) }
        guard !tokens.isEmpty else { return [] }
        let labels = lock.withLock { model.predictedLabels(forTokens: tokens) }
        var out: [Span] = []
        for (t, l) in zip(tokens, labels) where l != "O" {
            if let last = out.last, last.label == l { out[out.count - 1].text += " " + t } else { out.append(Span(label: l, text: t)) }
        }
        return out
    }

    /// Labels of spans the reading didn't use: a period named but no period, window, span or month read; a place
    /// named but no category, store or bill read; and so on. (It can't tell a detail read wrong, only one not read.)
    func unread(_ tags: [[String]], reading details: [String], restated: String) -> [String] {
        let keys = Set(details.compactMap { $0.split(separator: "=").first.map(String.init) })
        func has(_ k: [String]) -> Bool { !keys.isDisjoint(with: k) }
        var out: [String] = []
        for t in tags {
            guard let label = t.first else { continue }
            let read: Bool = switch label {
            case "PERIOD", "MONTH", "DAYS": has(["period", "days", "span", "months", "month"])
            case "STORE", "CATEGORY": has(["things", "streams"])
            case "BILL": has(["streams", "things"])
            case "ACCOUNT": has(["accounts"])
            case "AMOUNT": has(["amount"])
            default: true
            }
            if !read { out.append(label) }
        }
        return out
    }
}

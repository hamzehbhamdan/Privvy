import Testing
import Foundation
@testable import MoneyCore

/// Writes what the goldens answer now, for a person to compare with `Ask/Fixtures` when an answer changes on purpose.
/// Runs only with `ASK_GOLDEN_DUMP` set to a file path: `ASK_GOLDEN_DUMP=/tmp/now.json swift test --filter GoldenDump`.
/// Nothing is written to the fixtures; the diff is read and the fixtures are changed by hand (or by a script that is
/// read first), kind by kind.
@Suite struct GoldenDumpTests {
    static let path = ProcessInfo.processInfo.environment["ASK_GOLDEN_DUMP"]

    @Test(.enabled(if: path != nil)) func dumpWhatTheGoldensAnswerNow() async throws {
        let qs = try await QuestionReadingTests.questions()
        var typed: [[String: String]] = []
        for g in Golden.typed {
            guard let kind = QuestionKind.named(g.type) else { continue }
            let r = await qs.read(g.normalized, for: kind, fill: QuestionReadingTests.fill(for: g))
            let a = await qs.answer(kind, r)
            let model = FakeModel(kind: g.type, picks: QuestionReadingTests.fill(for: g), verdict: g.confirm ?? "failed")
            let outcome = await TypedAsk(questions: qs, model: model).ask(g.question, normalized: g.normalized)
            var row = ["id": g.id, "type": g.type, "details": qs.describe(r).joined(separator: "|"),
                       "description": a?.description ?? "(none)", "answer": a?.text ?? "(none)"]
            switch outcome {
            case .cantAnswer(let text, _, _): row["outcome"] = "cantAnswer"; row["text"] = text
            case .answered: row["outcome"] = "answered"
            case .didYouMean: row["outcome"] = "didYouMean"
            case .askBack: row["outcome"] = "askBack"
            case .reply(let text): row["outcome"] = "reply"; row["text"] = text
            }
            typed.append(row)
        }
        var tap: [[String: String]] = []
        for g in Golden.tap {
            guard let kind = QuestionKind.named(g.type) else { continue }
            let r = await qs.read(g.question, for: kind, fill: nil)
            let a = await qs.answer(kind, r)
            tap.append(["key": g.key, "type": g.type, "description": a?.description ?? "(none)", "text": a?.text ?? "(none)"])
        }
        let data = try JSONSerialization.data(withJSONObject: ["typed": typed, "tap": tap], options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(fileURLWithPath: try #require(Self.path)))
    }

    /// `ASK_READ_DUMP=in.json:out.json`: reads each `{kind, q}` in `in.json` as that kind (code alone, no model) and
    /// writes the reading, the sentence, any question back and the answer, to look over by hand. For dev sets only
    /// (`tools/kind-classifier/Fixtures/dev-*`): never guided, held-out or blind sets.
    static let readDump = ProcessInfo.processInfo.environment["ASK_READ_DUMP"]

    @Test(.enabled(if: readDump != nil)) func dumpHowQuestionsAreRead() async throws {
        let paths = try #require(Self.readDump).split(separator: ":", maxSplits: 1).map(String.init)
        let items = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: paths[0]))) as? [[String: String]] ?? []
        let qs = try await QuestionReadingTests.questions()
        var out: [[String: String]] = []
        for item in items {
            guard let id = item["kind"], let q = item["q"], let kind = QuestionKind.named(id) else { continue }
            let r = await qs.read(q, for: kind, fill: nil)
            let a = await qs.answer(kind, r)
            var row = ["kind": id, "q": q, "details": qs.describe(r).joined(separator: "|"),
                       "sentence": SentencePart.plain(qs.sentence(kind, r)), "answer": a?.text ?? "(none)"]
            if let back = await qs.askBack(kind, r, q) { row["askBack"] = back.question }
            out.append(row)
        }
        let data = try JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(fileURLWithPath: paths[1]))
    }
}

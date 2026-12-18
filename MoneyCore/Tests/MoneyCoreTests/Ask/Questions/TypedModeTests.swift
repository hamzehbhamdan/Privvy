import Testing
import Foundation
@testable import MoneyCore

/// A classifier that says one kind, this sure.
struct FakeClassifier: KindClassifier {
    var id: String
    var confidence: Double = 0.9
    func kinds(of question: String) async -> [KindGuess] { [KindGuess(id: id, confidence: confidence)] }
}

/// Apple's part, counting what it was asked.
final class CountingModel: QuestionModel, @unchecked Sendable {
    private let inner: FakeModel
    private let lock = NSLock()
    private var _kinds = 0, _picks = 0, _checks = 0, _answerChecks = 0, _restatementChecks = 0
    init(_ inner: FakeModel) { self.inner = inner }
    var kinds: Int { lock.withLock { _kinds } }
    var picks: Int { lock.withLock { _picks } }
    var checks: Int { lock.withLock { _checks } }
    /// Answer checks asked so far (`answerCheck`), and the restatement checks (`restatementCheck`).
    var answerChecks: Int { lock.withLock { _answerChecks } }
    var restatementChecks: Int { lock.withLock { _restatementChecks } }
    var calls: Int { kinds + picks + checks + answerChecks + restatementChecks }

    func kind(of question: String, instructions: String, ids: [String]) async -> String? {
        lock.withLock { _kinds += 1 }
        return await inner.kind(of: question, instructions: instructions, ids: ids)
    }
    func pick(_ question: String, about: String, from options: [String]) async -> String? {
        lock.withLock { _picks += 1 }
        return await inner.pick(question, about: about, from: options)
    }
    func check(_ question: String, shows: String) async -> String {
        lock.withLock { _checks += 1 }
        return await inner.check(question, shows: shows)
    }
    func checkPlain(_ question: String, shows: String) async -> String {
        lock.withLock { _checks += 1 }
        return await inner.checkPlain(question, shows: shows)
    }
    func answerCheck(_ question: String, answer: String) async -> String {
        lock.withLock { _answerChecks += 1 }
        return await inner.answerCheck(question, answer: answer)
    }
    func restatementCheck(_ question: String, restated: String) async -> String {
        lock.withLock { _restatementChecks += 1 }
        return await inner.restatementCheck(question, restated: restated)
    }
}

@Suite struct TypedModeTests {
    static let lastMonth = "How much did I spend last month?"

    @Test func classifierAloneNeverAsksApple() async throws {
        let qs = try await QuestionReadingTests.questions()
        let apple = CountingModel(FakeModel(kind: "netWorth", picks: { _, o in o.first }, verdict: "no"))
        let ask = TypedAsk(questions: qs, model: apple, classifier: FakeClassifier(id: "spendTotal"), mode: .classifier)
        guard case .answered(let k, _, let a) = await ask.ask(Self.lastMonth, normalized: Self.lastMonth) else {
            Issue.record("the classifier's kind wasn't answered"); return
        }
        #expect(k.id == "spendTotal")
        #expect(a.text.contains("$"))
        // A detail code can't read is a blank to tap, never Apple's fill.
        let vague = "how much did I spend on it"
        let spendOn = TypedAsk(questions: qs, model: apple, classifier: FakeClassifier(id: "spendOn"), mode: .classifier)
        guard case .didYouMean(let k2, _) = await spendOn.ask(vague, normalized: vague) else {
            Issue.record("a missing detail showed a figure or declined"); return
        }
        #expect(k2.id == "spendOn")
        #expect(apple.calls == 0)
    }

    @Test func classifierNoneOrMissingDeclines() async throws {
        let qs = try await QuestionReadingTests.questions()
        for c in [FakeClassifier(id: "none"), FakeClassifier(id: "bogus")] as [FakeClassifier?] + [nil] {
            let ask = TypedAsk(questions: qs, model: FakeModel(kind: "spendTotal"), classifier: c, mode: .classifier)
            #expect(TypedAskTests.declineText(await ask.ask(Self.lastMonth, normalized: Self.lastMonth)) == qs.decline(nil),
                    "classifier \(c?.id ?? "nil")")
        }
    }

    @Test func cutoffShowsOnlyWhenSure() async throws {
        let qs = try await QuestionReadingTests.questions()
        let apple = CountingModel(FakeModel(kind: "spendTotal"))
        let unsure = TypedAsk(questions: qs, model: apple, classifier: FakeClassifier(id: "spendTotal", confidence: 0.5),
                              mode: .classifierCutoff(0.8))
        guard case .didYouMean(let k, _) = await unsure.ask(Self.lastMonth, normalized: Self.lastMonth) else {
            Issue.record("an unsure kind showed a figure"); return
        }
        #expect(k.id == "spendTotal")
        let sure = TypedAsk(questions: qs, model: apple, classifier: FakeClassifier(id: "spendTotal", confidence: 0.8),
                            mode: .classifierCutoff(0.8))
        guard case .answered = await sure.ask(Self.lastMonth, normalized: Self.lastMonth) else {
            Issue.record("a kind at the cutoff wasn't shown"); return
        }
        #expect(apple.calls == 0)
    }

    @Test func agreeNeedsTheSameKindThenApplesCheck() async throws {
        let qs = try await QuestionReadingTests.questions()
        // Same kind, and Apple says yes: shown.
        let yes = CountingModel(FakeModel(kind: "spendTotal", verdict: "yes"))
        let same = TypedAsk(questions: qs, model: yes, classifier: FakeClassifier(id: "spendTotal"), mode: .agree)
        guard case .answered(let k, _, _) = await same.ask(Self.lastMonth, normalized: Self.lastMonth) else {
            Issue.record("agreeing kinds weren't shown"); return
        }
        #expect(k.id == "spendTotal")
        #expect(yes.checks == 1)
        // Same kind, but Apple's check says no: not shown.
        let no = TypedAsk(questions: qs, model: FakeModel(kind: "spendTotal", verdict: "no"),
                          classifier: FakeClassifier(id: "spendTotal"), mode: .agree)
        guard case .didYouMean = await no.ask(Self.lastMonth, normalized: Self.lastMonth) else {
            Issue.record("Apple's no was ignored"); return
        }
        // Different kinds (or no classifier): Apple's sentence, no figure, and no check asked.
        for c in [FakeClassifier(id: "netWorth"), nil] as [FakeClassifier?] {
            let apple = CountingModel(FakeModel(kind: "spendTotal", verdict: "yes"))
            let ask = TypedAsk(questions: qs, model: apple, classifier: c, mode: .agree)
            guard case .didYouMean(let k2, _) = await ask.ask(Self.lastMonth, normalized: Self.lastMonth) else {
                Issue.record("disagreeing kinds showed a figure (\(c?.id ?? "nil"))"); continue
            }
            #expect(k2.id == "spendTotal")
            #expect(apple.checks == 0)
        }
    }

    @Test func rescueAsksAppleOnlyBelowTheCutoff() async throws {
        let qs = try await QuestionReadingTests.questions()
        func run(_ confidence: Double, apple: String) async -> (TypedOutcome, Int) {
            let model = CountingModel(FakeModel(kind: apple, verdict: "no"))
            let ask = TypedAsk(questions: qs, model: model, classifier: FakeClassifier(id: "spendTotal", confidence: confidence),
                               mode: .classifierRescue(cutoff: 0.8, floor: 0.4))
            let o = await ask.ask(Self.lastMonth, normalized: Self.lastMonth)
            return (o, model.calls)
        }
        // Sure: shown, Apple never asked.
        var (o, calls) = await run(0.9, apple: "netWorth")
        if case .answered(let k, _, _) = o { #expect(k.id == "spendTotal") } else { Issue.record("a sure kind wasn't shown") }
        #expect(calls == 0)
        // Unsure, and Apple picks the same kind: shown, after one call (Apple's pick, no fill or check).
        (o, calls) = await run(0.6, apple: "spendTotal")
        if case .answered = o {} else { Issue.record("Apple's agreement didn't show the answer") }
        #expect(calls == 1)
        // Unsure, and Apple picks another: no figure.
        (o, calls) = await run(0.6, apple: "netWorth")
        if case .didYouMean(let k, _) = o { #expect(k.id == "spendTotal") } else { Issue.record("a disagreement showed a figure") }
        // Below the floor: no figure, and Apple isn't asked.
        (o, calls) = await run(0.3, apple: "spendTotal")
        if case .didYouMean = o {} else { Issue.record("an answer below the floor was shown") }
        #expect(calls == 0)
    }

    /// The default is today's typed Ask: the classifier, if given, is never asked.
    @Test func appleModeIgnoresTheClassifier() async throws {
        let qs = try await QuestionReadingTests.questions()
        let ask = TypedAsk(questions: qs, model: FakeModel(kind: "spendTotal"), classifier: FakeClassifier(id: "netWorth"))
        guard case .answered(let k, _, _) = await ask.ask(Self.lastMonth, normalized: Self.lastMonth) else {
            Issue.record("apple mode changed"); return
        }
        #expect(k.id == "spendTotal")
    }
}

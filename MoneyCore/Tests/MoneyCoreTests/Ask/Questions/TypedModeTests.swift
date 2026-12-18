import Testing
import Foundation
@testable import MoneyCore

/// A classifier that says one kind, this sure.
struct FakeClassifier: KindClassifier {
    var id: String
    var confidence: Double = 0.9
    func kinds(of question: String) async -> [KindGuess] { [KindGuess(id: id, confidence: confidence)] }
}

/// A classifier that ranks several kinds, most likely first.
struct FakeRanking: KindClassifier {
    var guesses: [(String, Double)]
    func kinds(of question: String) async -> [KindGuess] { guesses.map { KindGuess(id: $0.0, confidence: $0.1) } }
}

/// Apple's part, counting what it was asked.
final class CountingModel: QuestionModel, @unchecked Sendable {
    private let inner: FakeModel
    private let lock = NSLock()
    private var _kinds = 0, _picks = 0, _checks = 0, _answerChecks = 0, _restatementChecks = 0
    private var _lastAnswer: String?, _lastRestated: String?, _lastQuestion: String?
    init(_ inner: FakeModel) { self.inner = inner }
    var kinds: Int { lock.withLock { _kinds } }
    var picks: Int { lock.withLock { _picks } }
    var checks: Int { lock.withLock { _checks } }
    /// Answer checks asked so far (`answerCheck`), and the restatement checks (`restatementCheck`).
    var answerChecks: Int { lock.withLock { _answerChecks } }
    var restatementChecks: Int { lock.withLock { _restatementChecks } }
    /// What the last answer check read (the answer's text) and the last restatement check read, and the words asked.
    var lastAnswer: String? { lock.withLock { _lastAnswer } }
    var lastRestated: String? { lock.withLock { _lastRestated } }
    var lastQuestion: String? { lock.withLock { _lastQuestion } }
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
        lock.withLock { _answerChecks += 1; _lastAnswer = answer; _lastQuestion = question }
        return await inner.answerCheck(question, answer: answer)
    }
    func restatementCheck(_ question: String, restated: String) async -> String {
        lock.withLock { _restatementChecks += 1; _lastRestated = restated; _lastQuestion = question }
        return await inner.restatementCheck(question, restated: restated)
    }
}

@Suite struct TypedModeTests {
    static let lastMonth = "How much did I spend last month?"

    @Test func classifierAloneNeverAsksApple() async throws {
        let qs = try await QuestionReadingTests.questions()
        let apple = CountingModel(FakeModel(kind: "netWorth", picks: { _, o in o.first }, verdict: "no"))
        let ask = TypedAsk(questions: qs, model: apple, classifier: FakeClassifier(id: "spendTotal"), mode: .classifier)
        guard case .answered(let k, _, let a, _) = await ask.ask(Self.lastMonth, normalized: Self.lastMonth) else {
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
        guard case .answered(let k, _, _, _) = await same.ask(Self.lastMonth, normalized: Self.lastMonth) else {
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
        if case .answered(let k, _, _, _) = o { #expect(k.id == "spendTotal") } else { Issue.record("a sure kind wasn't shown") }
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
        guard case .answered(let k, _, _, _) = await ask.ask(Self.lastMonth, normalized: Self.lastMonth) else {
            Issue.record("apple mode changed"); return
        }
        #expect(k.id == "spendTotal")
    }

    // MARK: Layered and the gate

    /// One layered run: the outcome and the Apple calls it cost.
    func layered(_ confidence: Double, answer: String = "yes", restatement: String = "same", kind: String = "spendTotal",
                 words: String = lastMonth, gate: Bool = false,
                 mode: TypedMode = .layered(unsure: 0.6, sure: 0.7)) async throws -> (TypedOutcome, CountingModel) {
        let qs = try await QuestionReadingTests.questions()
        let model = CountingModel(FakeModel(kind: "netWorth", answerVerdict: answer, restatementVerdict: restatement))
        let ask = TypedAsk(questions: qs, model: model, classifier: FakeClassifier(id: kind, confidence: confidence),
                           mode: mode, gate: gate)
        return (await ask.ask(words, normalized: words), model)
    }

    static func isShown(_ o: TypedOutcome) -> Bool { if case .answered = o { return true } else { return false } }
    static func isHidden(_ o: TypedOutcome) -> Bool { if case .didYouMean = o { return true } else { return false } }

    @Test func layeredSureShowsUnlessTheAnswerCheckSaysNo() async throws {
        for (verdict, shows) in [("yes", true), ("failed", true), ("no", false), ("partly", false)] {
            let (o, m) = try await layered(0.75, answer: verdict)
            #expect(Self.isShown(o) == shows, "sure, \(verdict)")
            #expect(Self.isHidden(o) == !shows, "sure, \(verdict)")
            #expect(m.calls == 1 && m.answerChecks == 1, "sure, \(verdict): \(m.calls) calls")
        }
        // Exactly at `sure` is sure.
        let (o, m) = try await layered(0.7)
        #expect(Self.isShown(o) && m.calls == 1 && m.restatementChecks == 0)
    }

    @Test func layeredUnsureNeedsSameAndYes() async throws {
        var (o, m) = try await layered(0.65, answer: "yes", restatement: "same")
        #expect(Self.isShown(o)); #expect(m.calls == 2 && m.restatementChecks == 1 && m.answerChecks == 1)
        (o, m) = try await layered(0.65, answer: "partly", restatement: "same")
        #expect(Self.isHidden(o)); #expect(m.calls == 2)
        (o, m) = try await layered(0.65, answer: "failed", restatement: "same")
        #expect(Self.isHidden(o))
        (o, m) = try await layered(0.65, answer: "yes", restatement: "different")
        #expect(Self.isHidden(o)); #expect(m.calls == 1 && m.answerChecks == 0)
        (o, m) = try await layered(0.65, answer: "yes", restatement: "failed")
        #expect(Self.isHidden(o)); #expect(m.calls == 1 && m.answerChecks == 0)
        // Exactly at `unsure` is unsure, not below it.
        (o, m) = try await layered(0.6)
        #expect(Self.isShown(o)); #expect(m.calls == 2)
    }

    @Test func layeredBelowUnsureAsksNothing() async throws {
        let (o, m) = try await layered(0.55)
        guard case .didYouMean(let k, _) = o else { Issue.record("\(o)"); return }
        #expect(k.id == "spendTotal")
        #expect(m.calls == 0)
    }

    /// "how much at X" asked of a kind that reads no store: the answer would leave out what was named.
    static let storeWords = "How much did I spend at DashDine last month?"

    @Test func gateHidesAnAnswerThatIgnoresANamedStore() async throws {
        var (o, m) = try await layered(0.75, kind: "spendTotal", words: Self.storeWords, gate: true)
        #expect(Self.isHidden(o), "\(o)"); #expect(m.calls == 0)
        // The same question with a type that reads the store shows (Apple says yes).
        (o, m) = try await layered(0.75, kind: "spendOn", words: Self.storeWords, gate: true)
        #expect(Self.isShown(o), "\(o)"); #expect(m.calls == 1)
        // In the no-Apple fallback too, and before any Apple call in the unsure band.
        (o, m) = try await layered(0.9, kind: "spendTotal", words: Self.storeWords, gate: true, mode: .classifierCutoff(0.8))
        #expect(Self.isHidden(o)); #expect(m.calls == 0)
        (o, m) = try await layered(0.65, kind: "spendTotal", words: Self.storeWords, gate: true)
        #expect(Self.isHidden(o)); #expect(m.calls == 0)
    }

    @Test func gateLetsThroughATypeThatReadsStreamsOrAccounts() async throws {
        let qs = try await QuestionReadingTests.questions()
        for (words, id, stream) in [("How much is my Streamflix a year, and how much at DashDine?", "recurringOne", true),
                                    ("How much is in my checking, and how much at DashDine?", "balance", false)] {
            let kind = try #require(QuestionKind.named(id))
            let r = await qs.read(words, for: kind, fill: nil)
            #expect(r.things.isEmpty && (stream ? !r.streams.isEmpty : !r.accounts.isEmpty), "\(id) reads the part it should")
            let (o, _) = try await layered(0.9, kind: id, words: words, gate: true, mode: .classifierCutoff(0.8))
            #expect(Self.isShown(o), "\(id) was gated: \(o)")
        }
    }

    @Test func gateCantFireWhereUnknowableStopsSpendOn() async throws {
        let qs = try await QuestionReadingTests.questions()
        let spendOn = try #require(QuestionKind.named("spendOn"))
        let words = "Am I ok on my DashDine budget this month?"
        #expect(qs.stopsUnknowable(words, spendOn) != nil, "the judgment words stop spendOn")
        #expect(qs.stopsUnknowable(words, try #require(QuestionKind.named("budgetLeft"))) == nil, "but a budget status is asked")
        // budgetLeft reads no store, and DashDine is named: with spendOn readable (no judgment words) the gate hides it.
        var (o, _) = try await layered(0.9, kind: "budgetLeft", words: Self.storeWords, gate: true, mode: .classifierCutoff(0.8))
        #expect(Self.isHidden(o), "\(o)")
        // With spendOn stopped, there are no things to ignore: the gate can't fire.
        (o, _) = try await layered(0.9, kind: "budgetLeft", words: words, gate: true, mode: .classifierCutoff(0.8))
        #expect(Self.isShown(o), "\(o)")
    }

    @Test func gateIsOffByDefault() async throws {
        // Built without the `gate:` argument: the default itself is off.
        let qs = try await QuestionReadingTests.questions()
        let model = CountingModel(FakeModel(kind: nil))
        let ask = TypedAsk(questions: qs, model: model, classifier: FakeClassifier(id: "spendTotal", confidence: 0.75),
                           mode: .layered(unsure: 0.6, sure: 0.7))
        let o = await ask.ask(Self.storeWords, normalized: Self.storeWords)
        #expect(Self.isShown(o), "\(o)"); #expect(model.calls == 1)
        // A question that names no store is never gated.
        let (o2, _) = try await layered(0.9, gate: true, mode: .classifierCutoff(0.8))
        #expect(Self.isShown(o2))
    }

    @Test func layeredReadsTheFirstChoiceOfAnAskBack() async throws {
        let qs = try await QuestionReadingTests.questions()
        let words = "was december my most expensive month?"
        let kind = try #require(QuestionKind.named("monthRank"))
        let back = try #require(await qs.askBack(kind, await qs.read(words, for: kind, fill: nil), words))
        let first = try #require(back.choices.first)
        let model = CountingModel(FakeModel(kind: nil, answerVerdict: "yes", restatementVerdict: "same"))
        let ask = TypedAsk(questions: qs, model: model, classifier: FakeClassifier(id: "monthRank", confidence: 0.65),
                           mode: .layered(unsure: 0.6, sure: 0.7))
        guard case .askBack(let k, _) = await ask.ask(words, normalized: words) else { Issue.record("not shown as an ask-back"); return }
        #expect(k.id == "monthRank")
        // monthRank is the only ask-back, and its first choice is the base reading with this month left out, so base
        // and first choice read alike here: the wiring can't be told from the base reading by this case. What it does
        // pin is that the first choice, not the second (the other tap), is what Apple read.
        #expect(back.choices[1].answer.text != first.answer.text)
        #expect(model.lastAnswer == first.answer.text)
        #expect(model.lastRestated == SentencePart.plain(qs.sentence(kind, first.reading)))
        #expect(model.lastQuestion == words)
        #expect(model.restatementChecks == 1 && model.answerChecks == 1)
    }

    @Test func missingPartScalesIntoTheBands() async throws {
        // 0.75 with a part missing is scaled by cutoff / cutoffWithMissingPart, to about 0.65: the unsure path.
        let scaled = 0.75 * 0.8 / 0.92
        #expect(scaled >= 0.6 && scaled < 0.7)
        let (o, m) = try await layered(scaled)
        #expect(Self.isShown(o)); #expect(m.restatementChecks == 1 && m.answerChecks == 1)
        let (o2, m2) = try await layered(scaled, restatement: "different")
        #expect(Self.isHidden(o2)); #expect(m2.answerChecks == 0)
    }

    @Test func aPartThatFailsToLoadPushesTheRawConfidenceIntoTheUnsureBand() async throws {
        // Two parts, one loaded: the manifest scales 0.75 by 0.8 / 0.92 (about 0.65), so layered takes the unsure path.
        let manifest = KindModelManifest(
            name: "t", parts: [.init(file: "a.mlmodel", reads: .plain), .init(file: "b.mlmodel", reads: .plain)],
            geometric: false, cutoff: 0.8, cutoffWithMissingPart: 0.92, appleLayered: .init(unsure: 0.6, sure: 0.7))
        let loaded = FakeClassifier(id: "spendTotal", confidence: 0.75)
        let missing = try #require(manifest.classifier([loaded, nil], placeholders: try await KindPlaceholdersTests.placeholders()))
        let all = try #require(manifest.classifier([loaded, loaded], placeholders: try await KindPlaceholdersTests.placeholders()))
        #expect(abs(try #require(await missing.kinds(of: "q").first).confidence - 0.75 * 0.8 / 0.92) < 1e-9)
        #expect(abs(try #require(await all.kinds(of: "q").first).confidence - 0.75) < 1e-9)
        let qs = try await QuestionReadingTests.questions()
        for (clf, restatements) in [(missing, 1), (all, 0)] as [(any KindClassifier, Int)] {
            let model = CountingModel(FakeModel(kind: nil, answerVerdict: "yes", restatementVerdict: "same"))
            let ask = TypedAsk(questions: qs, model: model, classifier: clf, mode: manifest.mode(apple: true))
            #expect(Self.isShown(await ask.ask(Self.lastMonth, normalized: Self.lastMonth)))
            #expect(model.restatementChecks == restatements)
        }
    }

    @Test func manifestModeLayeredOnlyWithApple() throws {
        let json = """
        {"name": "t", "geometric": true, "cutoff": 0.8, "cutoffWithMissingPart": 0.92, "appleRescueFloor": 0.5,
         "appleLayered": {"unsure": 0.6, "sure": 0.7}, "gate": true, "parts": []}
        """
        let m = try JSONDecoder().decode(KindModelManifest.self, from: Data(json.utf8))
        #expect(m.mode(apple: true) == .layered(unsure: 0.6, sure: 0.7))
        #expect(m.mode(apple: false) == .classifierCutoff(0.8))
        #expect(m.gates)
        // An old manifest has neither key: it loads, with the gate off and the rescue as before.
        let old = try JSONDecoder().decode(KindModelManifest.self, from: Data("""
        {"name": "t", "geometric": true, "cutoff": 0.8, "appleRescueFloor": 0.5, "parts": []}
        """.utf8))
        #expect(old.appleLayered == nil && old.gate == nil && !old.gates)
        #expect(old.mode(apple: true) == .classifierRescue(cutoff: 0.8, floor: 0.5))
        let plain = try JSONDecoder().decode(KindModelManifest.self, from: Data(#"{"name": "t", "geometric": true, "cutoff": 0.8, "parts": []}"#.utf8))
        #expect(plain.mode(apple: true) == .classifierCutoff(0.8))
    }

    // MARK: Guard B: neighbour types stand in

    /// One run of a ranking (the top type first) with the gate on.
    func ranked(_ guesses: [(String, Double)], words: String, answer: String = "yes", restatement: String = "same",
                mode: TypedMode = .layered(unsure: 0.6, sure: 0.7)) async throws -> (TypedOutcome, CountingModel) {
        let qs = try await QuestionReadingTests.questions()
        let model = CountingModel(FakeModel(kind: "netWorth", answerVerdict: answer, restatementVerdict: restatement))
        let ask = TypedAsk(questions: qs, model: model, classifier: FakeRanking(guesses: guesses), mode: mode, gate: true)
        return (await ask.ask(words, normalized: words), model)
    }

    static let cardWords = "How much is on my Granite card right now?"

    static func isUnsure(_ o: TypedOutcome) -> Bool? { if case .answered(_, _, _, let u) = o { return u } else { return nil } }

    /// Only the unsure band and a stand-in mark an answer unsure: the chat asks "How did I do?" under those.
    @Test func onlyTheUnsureBandAndAStandInAreMarkedUnsure() async throws {
        let (band, _) = try await layered(0.65)
        #expect(Self.isUnsure(band) == true)
        let (sure, _) = try await layered(0.75)
        #expect(Self.isUnsure(sure) == false)
        let (exactlySure, _) = try await layered(0.7)
        #expect(Self.isUnsure(exactlySure) == false)
        let (standIn, _) = try await ranked([("spendTotal", 0.8), ("balance", 0.15), ("netWorth", 0.05)], words: Self.cardWords)
        #expect(Self.isUnsure(standIn) == true)
        // The other modes never mark one.
        let qs = try await QuestionReadingTests.questions()
        for mode: TypedMode in [.classifier, .classifierCutoff(0.5), .classifierRescue(cutoff: 0.8, floor: 0.4)] {
            let ask = TypedAsk(questions: qs, model: FakeModel(kind: "spendTotal"),
                               classifier: FakeClassifier(id: "spendTotal", confidence: 0.9), mode: mode)
            #expect(Self.isUnsure(await ask.ask(Self.lastMonth, normalized: Self.lastMonth)) == false, "\(mode)")
        }
    }

    @Test func aNamedAccountLetsTheBalanceTypeStandInAfterSameAndYes() async throws {
        let qs = try await QuestionReadingTests.questions()
        let (o, m) = try await ranked([("spendTotal", 0.8), ("balance", 0.15), ("netWorth", 0.05)], words: Self.cardWords)
        guard case .answered(let k, let r, _, _) = o else { Issue.record("\(o)"); return }
        #expect(k.id == "balance" && !r.accounts.isEmpty)
        // Apple read the stand-in's own sentence, and both checks ran (a stand-in is never "sure").
        let balance = try #require(QuestionKind.named("balance"))
        #expect(m.lastRestated == SentencePart.plain(qs.sentence(balance, r)))
        #expect(m.restatementChecks == 1 && m.answerChecks == 1)
        // Any other verdict offers the stand-in's sentence, with no figure.
        for (answer, restatement) in [("no", "same"), ("partly", "same"), ("failed", "same"), ("yes", "different"), ("yes", "failed")] {
            let (o2, m2) = try await ranked([("spendTotal", 0.8), ("balance", 0.15)], words: Self.cardWords,
                                            answer: answer, restatement: restatement)
            guard case .didYouMean(let k2, _) = o2 else { Issue.record("\(answer)/\(restatement): \(o2)"); continue }
            #expect(k2.id == "balance", "\(answer)/\(restatement)")
            #expect(m2.restatementChecks == 1)
        }
    }

    @Test func thanUsualLetsTheAverageTypeStandIn() async throws {
        let words = "Did I spend more than usual on dining this month?"
        let (o, m) = try await ranked([("spendOn", 0.7), ("spendAverage", 0.25)], words: words)
        guard case .answered(let k, _, _, _) = o else { Issue.record("\(o)"); return }
        #expect(k.id == "spendAverage"); #expect(m.calls == 2)
        // The type that answers it is not second-guessed, and the cue changes nothing for it.
        let (o2, m2) = try await ranked([("spendAverage", 0.75), ("spendOn", 0.2)], words: words)
        guard case .answered(let k2, _, _, _) = o2 else { Issue.record("\(o2)"); return }
        #expect(k2.id == "spendAverage"); #expect(m2.calls == 1)
    }

    @Test func higherThanAgoLetsTheChangeTypeStandIn() async throws {
        let words = "Is my net worth higher than it was three months ago?"
        let (o, _) = try await ranked([("allBalances", 0.7), ("netWorthChange", 0.25)], words: words)
        guard case .answered(let k, _, _, _) = o else { Issue.record("\(o)"); return }
        #expect(k.id == "netWorthChange")
        // Without the second type in the top three, the top type is offered.
        let (o2, m2) = try await ranked([("allBalances", 0.7), ("spendTotal", 0.2), ("topStores", 0.06), ("netWorthChange", 0.04)],
                                        words: words)
        guard case .didYouMean(let k2, _) = o2 else { Issue.record("\(o2)"); return }
        #expect(k2.id == "allBalances"); #expect(m2.calls == 0)
    }

    @Test func withNoStandInTheTopTypeIsOffered() async throws {
        // Neither neighbour reads the card; one is below the 0.05 floor anyway.
        let (o, m) = try await ranked([("spendTotal", 0.8), ("spendByCategory", 0.12), ("topStores", 0.08)], words: Self.cardWords)
        guard case .didYouMean(let k, _) = o else { Issue.record("\(o)"); return }
        #expect(k.id == "spendTotal"); #expect(m.calls == 0)
        let (o2, _) = try await ranked([("spendTotal", 0.9), ("balance", 0.04)], words: Self.cardWords)
        guard case .didYouMean(let k2, _) = o2 else { Issue.record("\(o2)"); return }
        #expect(k2.id == "spendTotal", "a type under 0.05 doesn't stand in")
    }

    @Test func aStandInThatCantBeShownIsSkipped() async throws {
        // recurringOne can't read a bill from these words (a missing part), so the third type stands in.
        let (o, _) = try await ranked([("spendTotal", 0.7), ("recurringOne", 0.2), ("balance", 0.1)], words: Self.cardWords)
        guard case .answered(let k, _, _, _) = o else { Issue.record("\(o)"); return }
        #expect(k.id == "balance")
        // A neighbour that ignores the same thing doesn't stand in either.
        let (o2, _) = try await ranked([("spendTotal", 0.7), ("topStores", 0.2), ("balance", 0.1)], words: Self.cardWords)
        guard case .answered(let k2, _, _, _) = o2 else { Issue.record("\(o2)"); return }
        #expect(k2.id == "balance")
    }

    @Test func belowTheUnsureBandNoNeighbourStandsIn() async throws {
        // The top type is at 0.4, under the 0.6 band: the pick shows nothing here, so no neighbour is shown either,
        // even one that reads the card and would pass both of Apple's checks.
        let (o, m) = try await ranked([("spendTotal", 0.4), ("balance", 0.35), ("netWorth", 0.1)], words: Self.cardWords)
        guard case .didYouMean(let k, _) = o else { Issue.record("\(o)"); return }
        #expect(k.id == "spendTotal"); #expect(m.calls == 0)
        // At the band's edge the stand-in still works.
        let (o2, _) = try await ranked([("spendTotal", 0.6), ("balance", 0.3)], words: Self.cardWords)
        #expect(Self.isUnsure(o2) == true)
    }

    @Test func withoutAppleTheStandInIsOfferedNotShown() async throws {
        let (o, m) = try await ranked([("spendTotal", 0.9), ("balance", 0.08)], words: Self.cardWords, mode: .classifierCutoff(0.8))
        guard case .didYouMean(let k, _) = o else { Issue.record("\(o)"); return }
        #expect(k.id == "balance"); #expect(m.calls == 0)
    }

    @Test func aQuestionNamingNothingIsUnchangedByNeighbours() async throws {
        for (top, mode, calls) in [(0.75, TypedMode.layered(unsure: 0.6, sure: 0.7), 1), (0.65, .layered(unsure: 0.6, sure: 0.7), 2)] {
            let (o, m) = try await ranked([("spendTotal", top), ("balance", 0.2), ("netWorthChange", 0.05)], words: Self.lastMonth, mode: mode)
            guard case .answered(let k, _, _, _) = o else { Issue.record("\(o)"); continue }
            #expect(k.id == "spendTotal"); #expect(m.calls == calls)
        }
        // One word of an account's name ("day" in Rainy Day Savings) doesn't name the account.
        let (o3, m3) = try await ranked([("upcoming", 0.75), ("balance", 0.2)], words: "What's due in the next 30 days?")
        guard case .answered(let k3, _, _, _) = o3 else { Issue.record("\(o3)"); return }
        #expect(k3.id == "upcoming"); #expect(m3.calls == 1)
        // A named store with a type that reads it: untouched too.
        let (o, m) = try await ranked([("spendOn", 0.75), ("balance", 0.2)], words: Self.storeWords)
        #expect(Self.isShown(o)); #expect(m.calls == 1)
    }
}

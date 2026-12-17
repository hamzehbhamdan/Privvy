import Testing
import Foundation
@testable import MoneyCore

/// A model that says what a golden recorded Apple said.
struct FakeModel: QuestionModel {
    var kind: String?
    var picks: @Sendable (String, [String]) async -> String? = { _, _ in nil }
    var verdict: String = "yes"
    var plainVerdict: String = "failed"

    func kind(of question: String, instructions: String, ids: [String]) async -> String? { kind }
    func pick(_ question: String, about: String, from options: [String]) async -> String? { await picks(about, options) }
    func check(_ question: String, shows: String) async -> String { verdict }
    func checkPlain(_ question: String, shows: String) async -> String { plainVerdict }
}

@Suite struct TypedAskTests {
    @Test func goldensDecideAsMeasured() async throws {
        let qs = try await QuestionReadingTests.questions()
        var answered = 0, didYouMean = 0, cant = 0
        for g in Golden.typed {
            let kind = try #require(QuestionKind.named(g.type), "no kind \(g.type)")
            let model = FakeModel(kind: g.type, picks: QuestionReadingTests.fill(for: g), verdict: g.confirm ?? "failed")
            let outcome = await TypedAsk(questions: qs, model: model).ask(g.question, normalized: g.normalized)
            // Changed Dec 17 (reading fixes after the persona dev set): two words of a longer store's name in a row
            // are the store ("corner bean" is Corner Bean Coffee), so this asks what was spent there, offered as
            // spendOn; and "over budget by the 31st" no longer reads as the judgment "get by" (inside "budget by"),
            // so the projection asked for is offered, not declined.
            if g.id == "n-spending-32" {
                #expect(qs.fitted(kind, g.normalized).id == "spendOn", "\(g.id) fitted")
                guard case .didYouMean(let k, _) = outcome else { Issue.record("\(g.id): \(outcome)"); continue }
                #expect(k.id == "spendOn", "\(g.id) kind")
                didYouMean += 1
                continue
            }
            // Changed Dec 17 (the owner: interest an account earned is answerable): interest asked about alone is answered
            // with the interest, not all income.
            if g.id == "n-outside-02" {
                guard case .answered(let k, _, let a) = outcome else { Issue.record("\(g.id): \(outcome)"); continue }
                #expect(k.id == "incomeIn", "\(g.id) kind")
                #expect(a.text == "$72.12 of interest came in this year, across your accounts.", "\(g.id) answer")
                answered += 1
                continue
            }
            if g.id == "n-budget-20" {
                #expect(Self.declineText(outcome) == nil, "\(g.id) declined: \(outcome)")
                guard case .didYouMean = outcome else { Issue.record("\(g.id): \(outcome)"); continue }
                didYouMean += 1
                continue
            }
            // The golden's kind is already fitted: fitting it again must leave it alone.
            #expect(qs.fitted(kind, g.normalized).id == kind.id, "\(g.id) is not idempotent under fitted")
            // Changed since round 3: the amount is read now, so the purchases are offered (the recorded check failed);
            // a request to set an alert is turned away as something the app can't do.
            if ["n-spending-56", "n-spending-60"].contains(g.id) {
                guard case .didYouMean(let k, let r) = outcome else { Issue.record("\(g.id): \(outcome)"); continue }
                #expect(k.id == g.type && r.amount != nil, "\(g.id)")
                didYouMean += 1
                continue
            }
            if g.id == "n-outside-19" {
                guard case .reply(let text) = outcome else { Issue.record("\(g.id): \(outcome)"); continue }
                #expect(text == OutOfScope.actions.reply, "\(g.id)")
                cant += 1
                continue
            }
            if let want = g.answer {
                if g.shown {
                    guard case .answered(let k, _, let a) = outcome else { Issue.record("\(g.id): \(outcome)"); continue }
                    #expect(k.id == g.type, "\(g.id) kind")
                    #expect(a.text == want, "\(g.id) answer")
                    answered += 1
                } else {
                    guard case .didYouMean(let k, _) = outcome else { Issue.record("\(g.id): \(outcome)"); continue }
                    #expect(k.id == g.type, "\(g.id) kind")
                    didYouMean += 1
                }
            } else {
                #expect(Self.declineText(outcome) == g.text, "\(g.id)")
                cant += 1
            }
        }
        #expect(answered == 147, "answered \(answered)")
        #expect(didYouMean == 69, "didYouMean \(didYouMean)")
        #expect(cant == 12, "cant \(cant)")
    }

    @Test func failingModelNeverShowsAFigure() async throws {
        let qs = try await QuestionReadingTests.questions()
        let q = "How much did I spend last month?"
        for kind in [nil, "bogus", "none"] as [String?] {
            let outcome = await TypedAsk(questions: qs, model: FakeModel(kind: kind)).ask(q, normalized: q)
            #expect(Self.declineText(outcome) == qs.decline(nil), "kind \(kind ?? "nil")")
            if case .cantAnswer(let text, _, _) = outcome { #expect(text.contains("You can ask things like")) }
        }
        // The check fails, and so does the plain one: the sentence is offered, never a figure.
        let failing = FakeModel(kind: "spendTotal", verdict: "failed", plainVerdict: "failed")
        guard case .didYouMean(let k, _) = await TypedAsk(questions: qs, model: failing).ask(q, normalized: q) else {
            Issue.record("a failed check showed a figure"); return
        }
        #expect(k.id == "spendTotal")
        // The plain check is asked when the guided one fails, and its yes shows the figure.
        let rescued = FakeModel(kind: "spendTotal", verdict: "failed", plainVerdict: "yes")
        guard case .answered = await TypedAsk(questions: qs, model: rescued).ask(q, normalized: q) else {
            Issue.record("the plain check's yes was lost"); return
        }
        // A pick outside the options is no fill.
        let wild = FakeModel(kind: "spendOn", picks: { _, _ in "not in the list" })
        let outcome = await TypedAsk(questions: qs, model: wild).ask("how much did I spend on it", normalized: "how much did I spend on it")
        #expect(Self.declineText(outcome) == qs.decline(QuestionKind.named("spendOn")))
    }

    @Test func smallTalkAndOutOfScopeGetTheirReplies() async throws {
        let qs = try await QuestionReadingTests.questions()
        let ask = TypedAsk(questions: qs, model: FakeModel(kind: "none"))
        #expect(await ask.ask("thanks!", normalized: "thanks!") == .reply(SmallTalk.thanks.reply))
        #expect(await ask.ask("What's my credit score?", normalized: "What's my credit score?") == .reply(OutOfScope.creditScore.reply))
        #expect(await ask.ask("how is the market doing today", normalized: "how is the market doing today") == .reply(OutOfScope.markets.reply))
        // About "my" money, markets is not out of scope.
        let mine = "How is the market doing for my 401k"
        let outcome = await ask.ask(mine, normalized: mine)
        #expect(Self.declineText(outcome) == qs.decline(nil))
    }

    /// The whole text of a can't-answer outcome, nil for any other outcome.
    static func declineText(_ outcome: TypedOutcome) -> String? {
        if case .cantAnswer(let text, _, _) = outcome { text } else { nil }
    }

    /// The lead and the suggested questions rebuild the full text exactly, which is what the eval and the CLI print.
    @Test func declineLeadAndListRebuildTheText() async throws {
        let qs = try await QuestionReadingTests.questions()
        let ask = TypedAsk(questions: qs, model: FakeModel(kind: "none"))
        // No kind picked.
        let none = await ask.ask("How much did I spend last month?", normalized: "How much did I spend last month?")
        guard case .cantAnswer(let text, let lead, let suggested) = none else { Issue.record("\(none)"); return }
        #expect(lead == "I can't answer that yet.")
        #expect(suggested.map(\.id) == ["spendOn", "budgetLeft", "subscriptions"])
        #expect(Questions.declineText(lead: lead, suggested: suggested) == text)
        #expect(text == qs.decline(nil))
        // A period before the data starts.
        let q = "How much did I spend in January 2001?"
        let early = await TypedAsk(questions: qs, model: FakeModel(kind: "spendTotal")).ask(q, normalized: q)
        guard case .cantAnswer(let text2, let lead2, let suggested2) = early else { Issue.record("\(early)"); return }
        #expect(lead2.hasPrefix("Your data starts"))
        #expect(!suggested2.isEmpty)
        #expect(Questions.declineText(lead: lead2, suggested: suggested2) == text2)
        #expect(text2 == lead2 + " " + qs.decline(QuestionKind.named("spendTotal")).replacingOccurrences(of: "I can't answer that yet. ", with: ""))
    }
}

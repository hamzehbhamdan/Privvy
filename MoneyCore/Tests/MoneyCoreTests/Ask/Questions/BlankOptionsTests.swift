import Testing
import Foundation
@testable import MoneyCore

@Suite struct BlankOptionsTests {
    /// The demo world, changed by `change`.
    static func world(_ change: (inout Ledger) -> Void) async throws -> Questions {
        let base = try await AskWorld.insights()
        var ledger = base.ledger
        change(&ledger)
        return Questions(data: AskData(insights: Insights(ledger: ledger, netWorthDays: base.netWorthDays, today: base.today)))
    }

    static func periods(_ qs: Questions, _ kind: String) -> [Period] {
        qs.options(for: .period, in: QuestionKind.named(kind)!, Reading()).compactMap { if case .period(let p) = $0 { return p } else { return nil } }
    }

    static func months(_ qs: Questions, _ kind: String, _ slot: BlankSlot = .month) -> [MonthKey] {
        qs.options(for: slot, in: QuestionKind.named(kind)!, Reading()).compactMap { if case .month(let m) = $0 { return m } else { return nil } }
    }

    /// Every kind has a default that answers.
    static func expectAllDefaultsAnswer(_ qs: Questions, shown: [QuestionKind]) async {
        for kind in shown {
            guard let r = await qs.defaultReading(kind) else { Issue.record("\(kind.id) shown without a default"); continue }
            #expect(await qs.answer(kind, r) != nil, "\(kind.id) default has an answer")
        }
    }

    static func shown(_ qs: Questions) async -> [QuestionKind] {
        var out: [QuestionKind] = []
        for t in QuestionTopic.allCases { out += await qs.shownKinds(in: t) }
        return out
    }

    @Test func allThirtySixAreShownOnTheDemoWorld() async throws {
        let qs = try await QuestionReadingTests.questions()
        let shown = await Self.shown(qs)
        #expect(Set(shown.map(\.id)) == Set(QuestionKind.all.map(\.id)), "missing \(Set(QuestionKind.all.map(\.id)).subtracting(shown.map(\.id)))")
        #expect(shown.count == 36)
        await Self.expectAllDefaultsAnswer(qs, shown: shown)
    }

    @Test func listsStopAtTheFirstDay() async throws {
        // The demo world: nothing ends before the data starts, and the months reach back to the month it starts.
        let demo = try await QuestionReadingTests.questions()
        let start = try #require(demo.dataStart)
        for kind in ["spendTotal", "cashFlow", "incomeIn"] {
            #expect(Self.periods(demo, kind).allSatisfy { $0.range.end >= start }, "\(kind)")
        }
        for kind in ["monthCompare", "budgetOver", "budgetCategory"] {
            let ms = Self.months(demo, "\(kind)")
            #expect(ms.first == demo.today.monthKey && ms.last == start.monthKey && ms == ms.sorted(by: >), "\(kind)")
        }
        #expect(Self.months(demo, "budgetPastMonth").first == demo.today.monthKey.previous)

        // A new person: the data starts on the 1st of this month.
        let first = DayKey(2026, 12, 1)
        let qs = try await Self.world { $0.transactions = $0.transactions.filter { $0.day >= first } }
        #expect(qs.dataStart == first)
        for kind in QuestionKind.all {
            for slot in [BlankSlot.period, .month, .month2] {
                for v in qs.options(for: slot, in: kind, Reading()) {
                    switch v {
                    case .period(let p?): #expect(p.range.end >= first, "\(kind.id) \(p.words)")
                    case .month(let m): #expect(m >= first.monthKey, "\(kind.id) \(m)")
                    case .overMonths(let n): #expect(Bool(false), "\(kind.id) offers \(n) months of data that isn't there")
                    default: break
                    }
                }
            }
            if kind.id == "spendAverage" || kind.id == "incomeAverage" {
                #expect(qs.options(for: .overMonths, in: kind, Reading()).isEmpty, "\(kind.id) average spans")
            }
        }
        let shown = await Self.shown(qs)
        #expect(!shown.isEmpty)
        #expect(!shown.map(\.id).contains("budgetPastMonth") && !shown.map(\.id).contains("spendAverage"))
        await Self.expectAllDefaultsAnswer(qs, shown: shown)
    }

    @Test func kindsWithoutDataAreHiddenNotBroken() async throws {
        let qs = try await Self.world { l in
            let gone = Set(l.accounts.filter { $0.kind == .credit || $0.kind == .investment }.map(\.id))
            l.accounts = l.accounts.filter { !gone.contains($0.id) }
            l.transactions = l.transactions.filter { !gone.contains($0.accountID) }
            l.liabilities = l.liabilities.filter { !gone.contains($0.accountID) }
            l.holdings = []
            l.investmentTxns = []
            l.recurring = []
        }
        let shown = await Self.shown(qs)
        let ids = Set(shown.map(\.id))
        for hidden in ["recurringOne", "recurringCompare", "cardDebt", "cardPayment", "investments"] {
            #expect(!ids.contains(hidden), "\(hidden) is hidden")
            #expect(await qs.defaultReading(QuestionKind.named(hidden)!) == nil, "\(hidden) has no default")
        }
        #expect(ids.contains("spendTotal") && ids.contains("balance") && ids.contains("netWorth"))
        await Self.expectAllDefaultsAnswer(qs, shown: shown)
    }

    @Test func otherAmountAcceptsOnlyRealAmounts() {
        let cases: [(String, Cents?)] = [("120", 12000), ("$1,250.50", 125_050), ("0", nil), ("-5", nil), ("abc", nil),
                                         ("1000001", nil), ("1000000", 100_000_000), (" 75 ", 7500), ("12.345", nil), ("", nil)]
        for (typed, want) in cases { #expect(BlankOptions.amount(from: typed) == want, "\(typed)") }
    }
}

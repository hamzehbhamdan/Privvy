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
        qs.listed(.period, in: QuestionKind.named(kind)!).compactMap { if case .period(let p) = $0 { return p } else { return nil } }
    }

    /// A period starts on or after the first day of data, or is the calendar month the data starts in.
    static func startsInData(_ p: Period, _ start: DayKey) -> Bool {
        p.range.start >= start || p.range.start.monthKey == start.monthKey
    }

    static func months(_ qs: Questions, _ kind: String, _ slot: BlankSlot = .month) -> [MonthKey] {
        qs.listed(slot, in: QuestionKind.named(kind)!).compactMap { if case .month(let m) = $0 { return m } else { return nil } }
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
            #expect(Self.periods(demo, kind).allSatisfy { $0.range.end >= start && Self.startsInData($0, start) }, "\(kind)")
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
                for v in qs.listed(slot, in: kind) {
                    switch v {
                    case .period(let p?): #expect(p.range.end >= first && Self.startsInData(p, first), "\(kind.id) \(p.words)")
                    case .month(let m): #expect(m >= first.monthKey, "\(kind.id) \(m)")
                    case .overMonths(let n): #expect(Bool(false), "\(kind.id) offers \(n) months of data that isn't there")
                    default: break
                    }
                }
            }
            if kind.id == "spendAverage" || kind.id == "incomeAverage" {
                #expect(qs.listed(.overMonths, in: kind).isEmpty, "\(kind.id) average spans")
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

    /// A person with about two full months: nothing the sentences show is missing from its list.
    @Test func thinDataSentencesStayInTheirLists() async throws {
        let first = DayKey(2026, 10, 1)
        let qs = try await Self.world { $0.transactions = $0.transactions.filter { $0.day >= first } }
        func check(_ kind: QuestionKind, _ r: Reading, _ label: String) {
            for part in qs.sentence(kind, r) {
                guard case .blank(let b) = part else { continue }
                let options = qs.options(for: b.slot, in: kind, r)
                #expect(options.contains(b.value), "\(label) \(b.slot): \(b.text)")
                // Nothing offered reaches before the data, except this year as the year-to-date fallback (R17).
                for v in options {
                    switch v {
                    case .period(let p?):
                        let yearToDate = p.words == "this year" && ["spendByCategory", "topStores"].contains(kind.id)
                        #expect(p.range.start >= first || yearToDate, "\(label) \(b.slot) \(p.words)")
                    case .month(let m): #expect(m.firstDay >= first, "\(label) \(b.slot) \(m)")
                    case .overMonths(let n): #expect(n <= (kind.id == "cashFlow" ? 3 : 2), "\(label) \(b.slot) \(n) months")
                    default: break
                    }
                }
            }
        }
        let typed = [("spendAverage", "what do I spend in a typical month"), ("incomeAverage", "what's my average monthly income"),
                     ("cashFlow", "how much did I have left after spending"), ("spendTotal", "how much did I spend"),
                     ("incomeIn", "how much money came in"), ("monthCompare", "did I spend more this month than last month"),
                     ("netWorthChange", "how has my net worth changed")]
        for (id, words) in typed {
            let kind = QuestionKind.named(id)!
            check(kind, await qs.read(words, for: kind, fill: nil), words)
        }
        for kind in QuestionKind.all {
            if let r = await qs.defaultReading(kind) { check(kind, r, "default \(kind.id)") }
        }
        // The average spans stop at the full months there are.
        #expect(qs.listed(.overMonths, in: QuestionKind.named("spendAverage")!) == [.overMonths(2)])
    }

    /// An average over a person's 2 full months is over those 2 months, not 6 with 4 of them empty (R16).
    @Test func averagesUseOnlyTheMonthsTheDataHas() async throws {
        let first = DayKey(2026, 10, 1)
        let qs = try await Self.world { $0.transactions = $0.transactions.filter { $0.day >= first } }
        let s = qs.s
        let months = [MonthKey(year: 2026, month: 10), MonthKey(year: 2026, month: 11)]
        let spent = months.map { s.totalSpending(range: DayRange($0.firstDay, $0.lastDay)) }
        let kind = QuestionKind.named("spendAverage")!
        var r = await qs.read("what do I spend in a typical month", for: kind, fill: nil)
        #expect(r.overMonths == 6)
        let a = try #require(await qs.answer(kind, r))
        #expect(a.text.contains("averaged over the last 2 full months (October to November)"), "\(a.text)")
        #expect(a.figures.first == spent.reduce(0, +) / 2, "\(a.figures)")
        #expect(a.figures.dropFirst() == ArraySlice(spent))
        // The income average too, and a month before the data is never counted.
        let income = QuestionKind.named("incomeAverage")!
        r = await qs.read("what's my average monthly income", for: income, fill: nil)
        let b = try #require(await qs.answer(income, r))
        #expect(b.text.contains("over the last 2 full months"), "\(b.text)")
        // No full month yet: no answer, and the kind is not shown.
        let new = try await Self.world { $0.transactions = $0.transactions.filter { $0.day >= DayKey(2026, 12, 1) } }
        #expect(await new.answer(kind, Reading()) == nil)
        #expect(!(await Self.shown(new)).map(\.id).contains("spendAverage"))
    }

    /// One bill and one bank account: the pair questions are hidden, and a short reading has no answer (it never traps).
    @Test func shortReadingsAndSinglePairsAreHiddenNotBroken() async throws {
        let qs = try await Self.world { l in
            let keep = l.accounts.first { $0.kind == .depository && !["savings", "money market", "cd"].contains($0.subtype ?? "") }!
            l.accounts = [keep]
            l.transactions = l.transactions.filter { $0.accountID == keep.id }
            l.liabilities = []; l.holdings = []; l.investmentTxns = []
            l.recurring = [l.recurring.first { $0.isActive && $0.direction == .outflow && $0.source == .plaid }
                           ?? l.recurring.first { $0.isActive && $0.direction == .outflow }!]
        }
        let ids = Set((await Self.shown(qs)).map(\.id))
        #expect(ids.contains("recurringOne") && ids.contains("balance") && ids.contains("payFrom"))
        for hidden in ["recurringCompare", "balanceCompare"] { #expect(!ids.contains(hidden), "\(hidden)") }
        await Self.expectAllDefaultsAnswer(qs, shown: await Self.shown(qs))
        // Hand-built short readings: nil, never a crash. Every kind, with an empty reading.
        for kind in QuestionKind.all { _ = await qs.answer(kind, Reading()) }
        var one = Reading()
        let thing = Thing.category(CategoryID(rawValue: "dining"))
        one.things = [thing]
        #expect(await qs.answer(QuestionKind.named("spendCompare")!, one) == nil)
        #expect(await qs.answer(QuestionKind.named("recurringOne")!, Reading()) == nil)
        one.streams = []
        #expect(await qs.answer(QuestionKind.named("recurringCompare")!, one) == nil)
        one.accounts = [AccountPick(label: "Checking", cents: 100, kind: "checking")]
        #expect(await qs.answer(QuestionKind.named("balanceCompare")!, one) == nil)
        if let b = qs.k.activeOut.first {
            one.streams = [b]
            #expect(await qs.answer(QuestionKind.named("recurringCompare")!, one) == nil)
        }
    }

    /// No savings account: no Savings or Checking and savings choice, and the defaults still answer.
    @Test func accountListsHoldOnlyWhatThePersonHas() async throws {
        let qs = try await Self.world { l in
            let gone = Set(l.accounts.filter { $0.kind == .depository && ["savings", "money market", "cd"].contains($0.subtype ?? "") }.map(\.id))
            l.accounts = l.accounts.filter { !gone.contains($0.id) }
            l.transactions = l.transactions.filter { !gone.contains($0.accountID) }
        }
        for kind in ["balance", "balanceCompare", "payFrom"] {
            let labels = qs.listed(.account, in: QuestionKind.named(kind)!).compactMap { v -> String? in
                if case .account(let a) = v { return a.label } else { return nil }
            }
            #expect(labels.contains("Checking"), "\(kind) \(labels)")
            #expect(!labels.contains("Savings") && !labels.contains("Checking and savings"), "\(kind) \(labels)")
            let k = QuestionKind.named(kind)!
            let r = try #require(await qs.defaultReading(k), "\(kind) has a default")
            #expect(await qs.answer(k, r) != nil, "\(kind) answers")
        }
    }
}

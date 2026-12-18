import Testing
import Foundation
@testable import MoneyCore

/// What the answers say on data that is not the demo's: a loan, a manual asset, a yearly subscription, a refund, data
/// that starts on Oct 1 and investments tracked from Nov 20 (`AskWorld.mixed`). The demo has none of these, which is how
/// answers whose figures didn't add up passed every golden. Each fix has a test here that fails without it.
@Suite struct AskHonestyTests {
    // MARK: Helpers

    static func questions(_ insights: Insights? = nil, matcher: (any MerchantMatching)? = nil) async throws -> Questions {
        let ins: Insights
        if let insights { ins = insights } else { ins = try await AskWorld.mixed() }
        return Questions(data: AskData(insights: ins, matcher: matcher))
    }

    /// The kind's default reading, changed by `edit`, answered.
    static func answer(_ qs: Questions, _ id: String, _ edit: (inout Reading) -> Void = { _ in }) async throws -> QuestionAnswer {
        let kind = try #require(QuestionKind.named(id), "no kind \(id)")
        var r = try #require(await qs.defaultReading(kind), "\(id) has no default")
        edit(&r)
        return try #require(await qs.answer(kind, r), "\(id) has no answer")
    }

    static func sum(_ text: String) -> Cents { AnswerCheck.amounts(in: text).reduce(0, +) }
    static func money(_ c: Cents) -> String { MoneyFormat.string(c) }
    static let november = DayRange(DayKey(2026, 11, 1), DayKey(2026, 11, 30))
    static let october = DayRange(DayKey(2026, 10, 1), DayKey(2026, 10, 31))
    static let december = DayRange(DayKey(2026, 12, 1), AskWorld.today)

    /// The text between two markers.
    static func between(_ text: String, _ a: String, _ b: String) -> String {
        guard let s = text.range(of: a), let e = text.range(of: b, range: s.upperBound..<text.endIndex) else { return "" }
        return String(text[s.upperBound..<e.lowerBound])
    }

    /// A matcher that counts these merchants.
    static func counting(_ keys: Set<String>, byModel: Bool = false) -> PlaceListAnswerTests.Fixed {
        PlaceListAnswerTests.Fixed(counted: keys, reviewed: false, byModel: byModel)
    }

    // MARK: The world itself

    @Test func theMixedWorldHasWhatTheDemoLacks() async throws {
        let ins = try await AskWorld.mixed()
        let p = NetWorthParts.build(ins)
        #expect(p.cents(.loans) == 20_000_000 && p.cents(.otherAssets) == 40_000_000)
        #expect(p.totalCents == ins.netWorthCents)
        #expect(ins.bills.contains { $0.cadence == .yearly && $0.isSubscription })
        #expect(ins.ledger.transactions.contains { $0.amountCents == -25_000 })
        #expect(ins.ledger.transactions.map(\.day).min() == AskWorld.mixedStart)
        let first = try #require(ins.netWorthDays.first { $0.investmentsSource != .none })
        #expect(first.day == AskWorld.mixedInvestmentsFrom)
        // The days end where net worth stands.
        #expect(ins.netWorthDays.last?.totalCents == ins.netWorthCents)
    }

    // MARK: C1: big purchases

    @Test func bigPurchasesCountsListsAndTotalsPurchasesOnly() async throws {
        let ins = try await AskWorld.mixed()
        let qs = try await Self.questions(ins)
        // The refund is over $100 too: it must not be counted, listed, or taken off the total.
        let rows = ins.countedRows.filter { $0.flow == .spending && $0.txn.amountCents >= 10_000 && Self.december.contains($0.txn.day) }
        let refunds = ins.countedRows.filter { $0.txn.amountCents <= -10_000 && Self.december.contains($0.txn.day) }
        try #require(!refunds.isEmpty && rows.count >= 2)
        let a = try await Self.answer(qs, "bigPurchases") { r in
            r.amount = 10_000
            r.period = Period(range: Self.december, words: "this month")
        }
        let total = rows.reduce(Cents(0)) { $0 + $1.txn.amountCents }
        #expect(a.text.hasPrefix("I found \(rows.count) purchases over $100.00 this month, \(Self.money(total)) in all. The most recent:"), "\(a.text)")
        #expect(!a.text.contains("transaction") && !a.text.contains("Refund") && !a.text.contains("Payroll"))
        let listed = a.text.split(separator: "\n").dropFirst()
        #expect(listed.count == min(3, rows.count))
        // Every listed row is a purchase, newest first.
        let expected = rows.sorted { ($0.txn.day, $0.txn.id) > ($1.txn.day, $1.txn.id) }.prefix(3).map(\.txn.displayMerchant)
        for (line, name) in zip(listed, expected) { #expect(line.contains(name), "\(line)") }
        #expect(a.figures.contains(total))
        // One purchase says "1 purchase"; and when all the purchases are listed they add up to the total.
        let one = try await Self.answer(qs, "bigPurchases") { r in
            r.amount = 100_000
            r.period = Period(range: Self.december, words: "this month")
        }
        #expect(one.text.hasPrefix("I found 1 purchase over $1,000.00 this month, $1,850.00 in all."), "\(one.text)")
        #expect(Self.sum(one.text.components(separatedBy: "recent:")[1]) == 185_000)
        // None says so.
        let none = try await Self.answer(qs, "bigPurchases") { r in
            r.amount = 100_000_000
            r.period = Period(range: Self.december, words: "this month")
        }
        #expect(none.text == "I found no purchases over $1,000,000.00 this month.", "\(none.text)")
    }

    // MARK: C2: averages and months before the data

    @Test func runwayAveragesOverTheFullMonthsThereAreAndSaysHowMany() async throws {
        let ins = try await AskWorld.mixed()
        let qs = try await Self.questions(ins)
        let a = try await Self.answer(qs, "runway")
        let spent = [Self.october, Self.november].map { ins.summary.totalSpending(range: $0) }
        let avg = spent.reduce(0, +) / 2
        #expect(a.text.contains("average spending of \(Self.money(avg)) a month (the last 2 full months)"), "\(a.text)")
        #expect(!a.text.contains("6 full months"))
        // Six months would have divided by 6: months before the data are not $0.
        #expect(avg > spent.reduce(0, +) / 6)
        // Savings and checking, not the house.
        let p = qs.k.parts
        #expect(a.text.contains("with checking too, \(Self.money(p.cents(.cash) + p.cents(.savings)))"), "\(a.text)")
        #expect(a.figures.contains(p.cents(.cash) + p.cents(.savings)) && !a.figures.contains(p.cents(.cash) + p.cents(.savings) + p.cents(.otherAssets)))
    }

    @Test func runwayIsHiddenWithNoFullMonthAndAverageHelpersTakeTheMonths() async throws {
        // Data from Dec 1: December isn't over, so there is no full month.
        let ins = try await AskWorld.mixed(start: DayKey(2026, 12, 1), investmentsFrom: nil)
        let qs = try await Self.questions(ins)
        let runway = try #require(QuestionKind.named("runway"))
        #expect(qs.k.averagedMonths(6).isEmpty)
        let r = await qs.defaultReading(runway)
        if let r { #expect(await qs.answer(runway, r) == nil) }
        #expect(!(await qs.shownKinds(in: runway.topic)).contains { $0.id == "runway" })
        // The helpers can't fill missing months with zeros: they take the months, and none is no average.
        #expect(qs.k.averageSpending(over: []) == nil && qs.k.averageIncome(over: []) == nil)
        let full = try await Self.questions()
        let months = full.k.averagedMonths(6)
        #expect(months == [MonthKey(year: 2026, month: 10), MonthKey(year: 2026, month: 11)])
        #expect(full.k.averageSpending(over: months) == months.map { full.s.totalSpending(range: full.k.monthRange($0)) }.reduce(0, +) / 2)
    }

    @Test func monthRankUsesOnlyThisYearsFullMonthsFromTheDataOn() async throws {
        let qs = try await Self.questions()
        let a = try await Self.answer(qs, "monthRank")
        #expect(a.text.hasPrefix("Of this year's full months, you spent the most in November"), "\(a.text)")
        #expect(a.text.contains("and the least in October"))
        #expect(!a.text.contains("January") && !a.text.contains("$0.00"))
        // Data from Oct 15: October isn't full, so November is the only full month, and not called more than that.
        let mid = try await Self.questions(AskWorld.mixed(start: DayKey(2026, 10, 15), investmentsFrom: nil))
        let one = try await Self.answer(mid, "monthRank")
        #expect(one.text.hasPrefix("The only full month this year is November"), "\(one.text)")
        #expect(!one.text.contains("October") && !one.text.contains("least"))
        // No full month this year: hidden.
        let none = try await Self.questions(AskWorld.mixed(start: DayKey(2026, 12, 1), investmentsFrom: nil))
        let kind = try #require(QuestionKind.named("monthRank"))
        #expect(await none.answer(kind, Reading()) == nil)
    }

    @Test func incomeAverageStillAveragesTheMonthsItNames() async throws {
        let ins = try await AskWorld.mixed()
        let qs = try await Self.questions(ins)
        let a = try await Self.answer(qs, "incomeAverage")
        let incomes = [Self.october, Self.november].map { ins.summary.cashFlow(range: $0).income }
        #expect(a.text.contains("averaged \(Self.money(incomes.reduce(0, +) / 2)) a month over the last 2 full months"), "\(a.text)")
    }

    // MARK: C3: net worth over a span

    static func change(_ ins: Insights, _ span: NetWorthRange) throws -> NetWorthChange {
        try #require(NetWorthSeries.change(ins.netWorthDays, over: span, today: ins.today))
    }

    @Test func netWorthChangeNeverPrintsAFromToThatDoesntAddUp() async throws {
        let ins = try await AskWorld.mixed()
        let qs = try await Self.questions(ins)
        let c = try Self.change(ins, .oneMonth)
        try #require(c.cashOnly && c.investmentsSince == AskWorld.mixedInvestmentsFrom)
        // The change is cash and debts only, and says so; no start and end that would not add up to it.
        #expect(c.endCents - c.startCents != c.deltaCents)
        let a = try await Self.answer(qs, "netWorthChange") { $0.span = .oneMonth; $0.spans = [.oneMonth] }
        let dir = c.deltaCents >= 0 ? "up" : "down"
        #expect(a.text.hasPrefix("Investments are tracked only from Nov 20, so comparing like for like, your cash and debts went \(dir) \(Self.money(abs(c.deltaCents))) over the last month."), "\(a.text)")
        #expect(a.text.contains("Net worth today is \(Self.money(c.endCents))."))
        #expect(!a.text.contains(Self.money(c.startCents)) && !a.text.contains(" from $"))
        #expect(a.figures.contains(abs(c.deltaCents)) && !a.figures.contains(c.startCents))
        // Two spans, each as it can be said.
        let two = try await Self.answer(qs, "netWorthChange") { $0.spans = [.oneWeek, .oneMonth]; $0.span = .oneWeek }
        let week = try Self.change(ins, .oneWeek)
        #expect(!week.cashOnly)
        #expect(two.text.contains("Over the last week your net worth went"), "\(two.text)")
        #expect(two.text.contains("Over the last month your cash and debts went \(dir) \(Self.money(abs(c.deltaCents))) (investments are tracked only from Nov 20)"), "\(two.text)")
        #expect(!two.text.contains(Self.money(c.startCents)))
    }

    @Test func netWorthChangeSaysSinceWhenTheDataStartsAfterTheSpan() async throws {
        let ins = try await AskWorld.mixed(start: AskWorld.mixedStart, investmentsFrom: nil)
        let qs = try await Self.questions(ins)
        let c = try Self.change(ins, .threeMonths)
        try #require(!c.cashOnly && c.startDay == AskWorld.mixedStart)
        let a = try await Self.answer(qs, "netWorthChange") { $0.span = .threeMonths; $0.spans = [.threeMonths] }
        let dir = c.deltaCents >= 0 ? "up" : "down"
        #expect(a.text.hasPrefix("Since Oct 1 your net worth went \(dir) \(Self.money(abs(c.deltaCents))), from \(Self.money(c.startCents)) to \(Self.money(c.endCents))."), "\(a.text)")
        #expect(!a.text.contains("last 3 months"))
        // A span the data covers keeps "Over".
        let month = try await Self.answer(qs, "netWorthChange") { $0.span = .oneMonth; $0.spans = [.oneMonth] }
        #expect(month.text.hasPrefix("Over the last month your net worth went"), "\(month.text)")
    }

    @Test func netWorthChangeMentionsEstimatedInvestmentValues() async throws {
        let ins = try await AskWorld.mixed()
        let qs = try await Self.questions(ins)
        let c = try Self.change(ins, .oneWeek)
        let until = try #require(c.investmentsEstimatedUntil)
        let a = try await Self.answer(qs, "netWorthChange") { $0.span = .oneWeek; $0.spans = [.oneWeek] }
        #expect(a.text.hasSuffix("Investment values through Dec 9 are estimates."), "\(a.text)")
        #expect(until == DayKey(2026, 12, 9))
        // Nothing estimated, nothing said.
        var days = ins.netWorthDays
        for i in days.indices where days[i].investmentsSource == .estimated { days[i].investmentsSource = .reading }
        let plain = Questions(data: AskData(insights: Insights(ledger: ins.ledger, netWorthDays: days, today: ins.today)))
        let b = try await Self.answer(plain, "netWorthChange") { $0.span = .oneWeek; $0.spans = [.oneWeek] }
        #expect(!b.text.contains("estimates"))
    }

    @Test func netWorthHighAndLowComparesLikeForLike() async throws {
        let ins = try await AskWorld.mixed()
        let qs = try await Self.questions(ins)
        let c = try Self.change(ins, .oneMonth)
        try #require(c.cashOnly)
        let a = try await Self.answer(qs, "netWorthHigh") { $0.span = .oneMonth; $0.spans = [.oneMonth] }
        // Only the days from when investments are tracked: before it the totals leave them out.
        let totals = ins.netWorthDays.filter { $0.day >= AskWorld.mixedInvestmentsFrom }.map(\.totalCents)
        let hi = try #require(totals.max()), lo = try #require(totals.min())
        #expect(a.text.hasPrefix("Investments are tracked only from Nov 20. Since then your net worth was highest at \(Self.money(hi)) and lowest at \(Self.money(lo)), and is \(Self.money(ins.netWorthCents)) now."), "\(a.text)")
        #expect(a.text.contains("your cash and debts went"), "\(a.text)")
        #expect(!a.text.contains("It started at"))
        // The unmixed high and low of the whole window would be lower than any day with investments.
        #expect(c.minCents < lo)
        #expect(!a.text.contains(Self.money(c.minCents)))
        // With the data starting after the span, it says since.
        let from = try await Self.questions(AskWorld.mixed(start: AskWorld.mixedStart, investmentsFrom: nil))
        let b = try await Self.answer(from, "netWorthHigh") { $0.span = .oneYear; $0.spans = [.oneYear] }
        #expect(b.text.hasPrefix("Since Oct 1 your net worth was highest at"), "\(b.text)")
        #expect(b.text.contains("It started at"))
    }

    @Test func theSpanListOffersOnlySpansTheDataReaches() async throws {
        func spans(_ qs: Questions) -> [NetWorthRange] {
            qs.listed(.span, in: QuestionKind.named("netWorthChange")!).compactMap { if case .span(let s) = $0 { return s } else { return nil } }
        }
        // Two months of data: a week, a month and all of it; not 3 or 6 months or a year.
        #expect(spans(try await Self.questions()) == [.oneWeek, .oneMonth, .all])
        // A year of data: every span.
        #expect(spans(try await QuestionReadingTests.questions()) == NetWorthRange.allCases)
        // Data that starts 5 days ago reaches none of them: the shortest stays.
        let short = try await Self.questions(AskWorld.mixed(start: AskWorld.today.adding(days: -5), investmentsFrom: nil))
        #expect(spans(short) == [.oneWeek, .all])
        // The span a question names is offered too, as the current one.
        let kind = try #require(QuestionKind.named("netWorthChange"))
        var r = Reading()
        r.span = .oneYear
        #expect(short.options(for: .span, in: kind, r).contains(.span(.oneYear)))
    }

    // MARK: C4 and I1: cards, loans and other assets

    @Test func cardDebtIsTheCardsAloneAndListsWhatItSums() async throws {
        let ins = try await AskWorld.mixed()
        let qs = try await Self.questions(ins)
        let a = try await Self.answer(qs, "cardDebt")
        let cards = ins.ledger.accounts.filter { $0.kind == .credit }
        let owed = cards.reduce(Cents(0)) { $0 + ($1.currentCents ?? 0) }
        #expect(a.text == "You owe \(Self.money(owed)) across your cards: " + cards.map { "\($0.name) \(Self.money($0.currentCents ?? 0))" }.joined(separator: ", ") + ".", "\(a.text)")
        #expect(!a.text.contains("Hillside") && !a.text.contains("$200,000"))
        #expect(Self.sum(a.text.components(separatedBy: "cards: ")[1]) == owed)
        #expect(a.figures.first == owed)
    }

    @Test func everyCardsFigureIsCardsOnly() async throws {
        let ins = try await AskWorld.mixed()
        let qs = try await Self.questions(ins)
        let owed = qs.k.parts.cents(.cards)
        #expect(owed == 279_780 && qs.k.parts.debtsCents == owed + 20_000_000)
        // The account choices, a typed fill, a word read from a question and the sentence's own list.
        let kind = try #require(QuestionKind.named("balance"))
        let picks = qs.options(for: .account, in: kind, Reading()).compactMap { if case .account(let a) = $0 { return a } else { return nil } }
        #expect(picks.first { $0.label == "Owed on your cards" }?.cents == owed)
        #expect(qs.accountsIn("how much do I owe on my cards").first { $0.kind == "cards" }?.cents == owed)
        let filled = await qs.read("what do I owe", for: kind, fill: { _, options in options.contains("All cards") ? "All cards" : nil })
        #expect(filled.accounts.first?.cents == owed)
        // Paying from checking: "my credit cards" is the cards' balances, not the loan.
        let r = qs.setting(Reading(), .paying, to: .paying([Questions.allCards], cardPaymentsOnly: false), in: QuestionKind.named("payFrom")!)
        #expect(r.accounts.first { $0.kind == "cards" }?.cents == owed)
    }

    @Test func netWorthAndAllBalancesNameLoansAndOtherAssets() async throws {
        let ins = try await AskWorld.mixed()
        let qs = try await Self.questions(ins)
        let p = qs.k.parts
        let nw = try await Self.answer(qs, "netWorth")
        #expect(nw.text == "Your net worth is \(Self.money(ins.netWorthCents)): checking \(Self.money(p.cents(.cash))), savings \(Self.money(p.cents(.savings))), investments \(Self.money(p.cents(.investments))) and other assets \(Self.money(40_000_000)), less \(Self.money(p.cents(.cards))) owed on cards and \(Self.money(20_000_000)) owed on loans.", "\(nw.text)")
        // The parts add up to the total.
        let parts = nw.text.components(separatedBy: ": ")[1].components(separatedBy: ", less ")
        #expect(Self.sum(parts[0]) - Self.sum(parts[1]) == ins.netWorthCents)
        let all = try await Self.answer(qs, "allBalances")
        #expect(all.text.contains("Hillside Mortgage \(Self.money(20_000_000))") && all.text.contains("Lake House \(Self.money(40_000_000))"), "\(all.text)")
        #expect(all.text.contains("\(Self.money(40_000_000)) in other assets") && all.text.contains("\(Self.money(20_000_000)) owed on loans"))
        #expect(all.text.contains("\(Self.money(p.cents(.cash) + p.cents(.savings))) in checking and savings"))
        // The list adds up to net worth, and so does the "In all".
        let listed = Self.between(all.text, "Your accounts: ", ". In all: ")
        let liabilities = Set(ins.ledger.accounts.filter { $0.kind.isLiability }.map(\.name))
        var net: Cents = 0
        for item in listed.components(separatedBy: ", ") {
            let name = item.components(separatedBy: " $")[0]
            net += liabilities.contains(name) ? -Self.sum(item) : Self.sum(item)
        }
        #expect(net == ins.netWorthCents, "the accounts add up to \(net)")
        let inAll = Self.between(all.text, ". In all: ", ". Net worth: ")
        var total: Cents = 0
        for piece in inAll.replacingOccurrences(of: " and ", with: ", ").components(separatedBy: ", ") {
            total += piece.contains("owed") ? -Self.sum(piece) : Self.sum(piece)
        }
        #expect(total == ins.netWorthCents)
    }

    @Test func allBalancesListsTheAccountsItTotals() async throws {
        // A counted account that is hidden is in the totals, so it is in the list; one left out of net worth is in neither.
        let base = try await AskWorld.mixed()
        var ledger = base.ledger
        let hidden = try #require(ledger.accounts.firstIndex { $0.id == "acc_savings" })
        ledger.accounts[hidden].isHidden = true
        let ira = try #require(ledger.accounts.firstIndex { $0.id == "acc_ira" })
        ledger.accounts[ira].includeInNetWorth = false
        let ins = Insights(ledger: ledger, netWorthDays: base.netWorthDays, today: base.today)
        let qs = try await Self.questions(ins)
        let all = try await Self.answer(qs, "allBalances")
        #expect(all.text.contains("Rainy Day Savings") && !all.text.contains("Northpoint IRA"), "\(all.text)")
        let inAll = Self.between(all.text, ". In all: ", ". Net worth: ")
        var total: Cents = 0
        for piece in inAll.replacingOccurrences(of: " and ", with: ", ").components(separatedBy: ", ") {
            total += piece.contains("owed") ? -Self.sum(piece) : Self.sum(piece)
        }
        #expect(total == ins.netWorthCents)
    }

    @Test func checkingAndSavingsLeavesOutManualAssets() async throws {
        let qs = try await Self.questions()
        let p = qs.k.parts
        #expect(qs.k.cashAndSavings == p.cents(.cash) + p.cents(.savings))
        let kind = try #require(QuestionKind.named("balance"))
        let picks = qs.options(for: .account, in: kind, Reading()).compactMap { if case .account(let a) = $0 { return a } else { return nil } }
        #expect(picks.first { $0.label == "Checking and savings" }?.cents == 4_373_230)
        #expect(qs.accountsIn("how much cash do I have").contains { $0.label == "Checking and savings" && $0.cents == 4_373_230 })
    }

    // MARK: I2: months before the data

    static func typed(_ question: String, kind: String, over insights: Insights? = nil) async throws -> TypedOutcome {
        let qs = try await questions(insights)
        return await TypedAsk(questions: qs, model: FakeModel(kind: kind)).ask(question, normalized: question)
    }

    static func declined(_ outcome: TypedOutcome) -> String? {
        if case .cantAnswer(_, let lead, _) = outcome { lead } else { nil }
    }

    @Test func typedQuestionsAboutMonthsBeforeTheDataDecline() async throws {
        let starts = "Your data starts Oct 1, 2026, so I have nothing in"
        // monthCompare (`months`), both named.
        let compare = try await Self.typed("did I spend more in March than February", kind: "monthCompare")
        #expect(Self.declined(compare) == "\(starts) March.", "\(compare)")
        // One month before, one after.
        let mixed = try await Self.typed("did I spend more in November than February", kind: "monthCompare")
        #expect(Self.declined(mixed) == "\(starts) February.", "\(mixed)")
        // The budget kinds read `month`.
        let budget = try await Self.typed("How did I do against my budget in April", kind: "budgetPastMonth")
        #expect(Self.declined(budget) == "\(starts) April.", "\(budget)")
        // A month the data has is not declined.
        let ok = try await Self.typed("did I spend more in November than October", kind: "monthCompare")
        guard case .answered = ok else { Issue.record("\(ok)"); return }
        let past = try await Self.typed("How did I do against my budget in November", kind: "budgetPastMonth")
        guard case .answered = past else { Issue.record("\(past)"); return }
    }

    @Test func typedAveragesOverMoreMonthsThanTheDataHasDecline() async throws {
        let long = try await Self.typed("what do I spend on average over the last 6 months", kind: "spendAverage")
        #expect(Self.declined(long) == "Your data starts Oct 1, 2026, so I only have 2 full months, not 6.", "\(long)")
        let income = try await Self.typed("what's my average income over the past year", kind: "incomeAverage")
        #expect(Self.declined(income) == "Your data starts Oct 1, 2026, so I only have 2 full months, not 12.", "\(income)")
        let flow = try await Self.typed("how much was left each month over the last 6 months", kind: "cashFlow")
        #expect(Self.declined(flow)?.hasPrefix("Your data starts Oct 1, 2026, so I only have 3 months, not 6.") == true, "\(flow)")
        // Not named: it takes the months there are, and says how many.
        let typical = try await Self.typed("what do I spend in a typical month", kind: "spendAverage")
        guard case .answered(_, _, let a, _) = typical else { Issue.record("\(typical)"); return }
        #expect(a.text.contains("averaged over the last 2 full months"), "\(a.text)")
        // As many as it has is fine.
        let two = try await Self.typed("what do I spend on average over the last 2 months", kind: "spendAverage")
        guard case .answered = two else { Issue.record("\(two)"); return }
        // No full month: say so.
        let none = try await Self.typed("what do I spend on average over the last 3 months", kind: "spendAverage",
                                        over: AskWorld.mixed(start: DayKey(2026, 12, 1), investmentsFrom: nil))
        #expect(Self.declined(none) == "Your data starts Dec 1, 2026, so I have no full month to average yet.", "\(none)")
    }

    // MARK: I4: places for two months compared

    static func placesInBothMonths(_ ins: Insights) -> [MerchantCandidate] {
        func spend(_ r: DayRange) -> [String: MerchantCandidate] { Dictionary(uniqueKeysWithValues: ins.summary.merchantCandidates(in: r).map { ($0.key, $0) }) }
        let oct = spend(Self.october), nov = spend(Self.november), dec = spend(Self.december)
        return oct.values.filter { ($0.cents) > 0 && (nov[$0.key]?.cents ?? 0) > 0 && (dec[$0.key]?.cents ?? 0) > 0 && $0.name != "Maple Court Apartments" }
            .sorted { $0.name < $1.name }
    }

    @Test func monthCompareSumsEachPlaceOverTheTwoMonthsOnly() async throws {
        let ins = try await AskWorld.mixed()
        let two = Array(Self.placesInBothMonths(ins).prefix(2))
        try #require(two.count == 2)
        let qs = try await Self.questions(ins, matcher: Self.counting(Set(two.map(\.key))))
        let kind = try #require(QuestionKind.named("monthCompare"))
        var r = Reading()
        r.things = [.list(phrase: "groceries", title: "Groceries")]
        r.months = [MonthKey(year: 2026, month: 12), MonthKey(year: 2026, month: 10)]
        // The two ranges, and the widest one the place list screen opens on.
        #expect(qs.placeRanges(kind, r) == [Self.december, Self.october])
        #expect(qs.placesRange(kind, r) == DayRange(DayKey(2026, 10, 1), AskWorld.today))
        let a = try #require(await qs.answer(kind, r))
        let places = try #require(a.places.first).places
        #expect(places.count == 2)
        for place in places {
            let dec = try #require(ins.summary.merchantCandidates(in: Self.december).first { $0.key == place.key })
            let oct = try #require(ins.summary.merchantCandidates(in: Self.october).first { $0.key == place.key })
            let nov = try #require(ins.summary.merchantCandidates(in: Self.november).first { $0.key == place.key })
            #expect(place.cents == dec.cents + oct.cents, "\(place.name)")
            #expect(place.cents != dec.cents + oct.cents + nov.cents)
            #expect(a.text.contains("\(place.name) \(Self.money(place.cents))"), "\(a.text)")
        }
        // And the answer's own figures are those of the two months.
        let total = qs.s.spending(on: .phrase("groceries"), in: Self.december, merchants: Set(two.map(\.key))).cents
            + qs.s.spending(on: .phrase("groceries"), in: Self.october, merchants: Set(two.map(\.key))).cents
        #expect(places.map(\.cents).reduce(0, +) == total)
        // The default pair is this month and last, which touch: the same as one range.
        r.months = []
        #expect(qs.placeRanges(kind, r) == [Self.december, Self.november])
    }

    @Test func spendAverageCountsPlacesOverTheMonthsItAverages() async throws {
        let ins = try await AskWorld.mixed()
        let two = Array(Self.placesInBothMonths(ins).prefix(2))
        let qs = try await Self.questions(ins, matcher: Self.counting(Set(two.map(\.key))))
        let kind = try #require(QuestionKind.named("spendAverage"))
        var r = Reading()
        r.things = [.list(phrase: "groceries", title: "Groceries")]
        // Six asked for, two there: only October and November, in full.
        r.overMonths = 6
        let range = DayRange(DayKey(2026, 10, 1), DayKey(2026, 11, 30))
        #expect(qs.placesRange(kind, r) == range && qs.placeRanges(kind, r) == [range])
        let a = try #require(await qs.answer(kind, r))
        let places = try #require(a.places.first).places
        for place in places {
            let want = ins.summary.merchantCandidates(in: range).first { $0.key == place.key }?.cents
            #expect(place.cents == want, "\(place.name)")
        }
        r.overMonths = 1
        #expect(qs.placesRange(kind, r) == Self.november)
    }

    // MARK: I5: together

    /// True when the text says the two aren't added together, and says nothing else about "together".
    static func togetherLeftOut(_ text: String) -> Bool {
        text.contains("aren't added together") && !text.replacingOccurrences(of: "aren't added together", with: "").contains("together")
    }

    @Test func togetherIsLeftOutWhenOneThingIsInsideTheOther() async throws {
        let ins = try await AskWorld.mixed()
        let qs = try await Self.questions(ins)
        let dining = Thing.category("dining")
        let juniper = Thing.store("Juniper Kitchen")
        let kind = try #require(QuestionKind.named("spendCompare"))
        var r = Reading()
        r.period = Period(range: Self.november, words: "in November")
        let inside = qs.spent(juniper, Self.november).cents, all = qs.spent(dining, Self.november).cents
        try #require(inside > 0 && all > inside)
        r.things = [dining, juniper]
        let a = try #require(await qs.answer(kind, r))
        #expect(Self.togetherLeftOut(a.text), "\(a.text)")
        #expect(!a.figures.contains(all + inside))
        // Two things that don't overlap are added.
        r.things = [dining, .category("shopping")]
        let b = try #require(await qs.answer(kind, r))
        #expect(b.text.contains("\(Self.money(qs.spent(dining, Self.november).cents + qs.spent(.category("shopping"), Self.november).cents)) together."), "\(b.text)")
        // A list that counts the store, against the store.
        let withList = try await Self.questions(ins, matcher: Self.counting(Set(ins.summary.merchantCandidates(in: Self.november)
            .filter { $0.name == "Juniper Kitchen" }.map(\.key))))
        r.things = [.list(phrase: "dinner", title: "Dinner"), juniper]
        let c = try #require(await withList.answer(kind, r))
        #expect(Self.togetherLeftOut(c.text), "\(c.text)")
        // monthCompare with the two things.
        let compare = try #require(QuestionKind.named("monthCompare"))
        var m = Reading()
        m.things = [dining, juniper]
        m.months = [MonthKey(year: 2026, month: 11), MonthKey(year: 2026, month: 10)]
        let d = try #require(await qs.answer(compare, m))
        #expect(d.text.contains("aren't added together") && !d.text.contains("You spent"), "\(d.text)")
        #expect(d.text.contains("Drinks & dining \(Self.money(all)) against") && d.text.contains("Juniper Kitchen \(Self.money(inside)) against"), "\(d.text)")
        m.things = [dining, .category("shopping")]
        let e = try #require(await qs.answer(compare, m))
        #expect(e.text.hasPrefix("You spent \(Self.money(all + qs.spent(.category("shopping"), Self.november).cents)) on Drinks & dining and Shopping in November"), "\(e.text)")
    }

    /// The mixed world with one November Juniper Kitchen purchase moved to Shopping: the store now has purchases in two
    /// categories, and the two categories share a merchant but no purchase.
    static func juniperInTwoCategories() async throws -> (Questions, Insights) {
        let ins = try await AskWorld.mixed()
        var ledger = ins.ledger
        let key = MerchantMatch.key("Juniper Kitchen")
        let moved = try #require(ledger.transactions.firstIndex {
            Self.november.contains($0.day) && $0.amountCents > 0 && MerchantMatch.key($0.merchantName ?? $0.name) == key
        })
        ledger.transactions[moved].userCategoryID = "shopping"
        ledger.transactions[moved].categoryID = "shopping"
        let changed = Insights(ledger: ledger, netWorthDays: ins.netWorthDays, today: ins.today)
        return (Questions(data: AskData(insights: changed)), changed)
    }

    @Test func twoCategoriesThatShareAMerchantAreAddedTogether() async throws {
        let (qs, _) = try await Self.juniperInTwoCategories()
        let dining = Thing.category("dining"), shopping = Thing.category("shopping")
        // The merchant is in both categories, but no purchase is.
        let d = qs.spent(dining, Self.november), s = qs.spent(shopping, Self.november)
        try #require(Set(d.merchants.map(\.key)).intersection(s.merchants.map(\.key)).isEmpty == false)
        let sum = d.cents + s.cents
        let kind = try #require(QuestionKind.named("spendCompare"))
        var r = Reading()
        r.period = Period(range: Self.november, words: "in November")
        r.things = [dining, shopping]
        let a = try #require(await qs.answer(kind, r))
        #expect(a.text.contains("\(Self.money(sum)) together."), "\(a.text)")
        #expect(!a.text.contains("aren't added together") && a.figures.contains(sum), "\(a.text)")
        let compare = try #require(QuestionKind.named("monthCompare"))
        var m = Reading()
        m.things = [dining, shopping]
        m.months = [MonthKey(year: 2026, month: 11), MonthKey(year: 2026, month: 10)]
        let b = try #require(await qs.answer(compare, m))
        #expect(b.text.hasPrefix("You spent \(Self.money(sum)) on Drinks & dining and Shopping in November"), "\(b.text)")
    }

    @Test func aStoreThatPartlyOverlapsACategorySaysSome() async throws {
        let (qs, _) = try await Self.juniperInTwoCategories()
        let shopping = Thing.category("shopping"), juniper = Thing.store("Juniper Kitchen")
        let a0 = qs.spent(shopping, Self.november).cents, b0 = qs.spent(juniper, Self.november).cents
        try #require(a0 > 0 && b0 > 0)
        let kind = try #require(QuestionKind.named("spendCompare"))
        var r = Reading()
        r.period = Period(range: Self.november, words: "in November")
        r.things = [shopping, juniper]
        let a = try #require(await qs.answer(kind, r))
        #expect(a.text.contains("Some purchases are in both, so they aren't added together."), "\(a.text)")
        #expect(!a.text.contains("One is part of the other") && !a.figures.contains(a0 + b0), "\(a.text)")
        let compare = try #require(QuestionKind.named("monthCompare"))
        var m = Reading()
        m.things = [shopping, juniper]
        m.months = [MonthKey(year: 2026, month: 11), MonthKey(year: 2026, month: 10)]
        let b = try #require(await qs.answer(compare, m))
        #expect(b.text.contains("Some purchases are in both, so they aren't added together.") && !b.text.contains("You spent"), "\(b.text)")
        // Three things with a shared purchase.
        r.things = [shopping, juniper, .category("dining")]
        let c = try #require(await qs.answer(kind, r))
        #expect(c.text.contains("Some purchases are in more than one of them, so they aren't added together."), "\(c.text)")
    }

    /// A list that counts one of a store's two merchant spellings, and another store besides, against the store.
    @Test func aListAndAStoreThatShareSomePurchasesSaySome() async throws {
        let ins = try await AskWorld.mixed()
        var ledger = ins.ledger
        let key = MerchantMatch.key("Juniper Kitchen")
        let moved = try #require(ledger.transactions.firstIndex {
            Self.november.contains($0.day) && $0.amountCents > 0 && MerchantMatch.key($0.merchantName ?? $0.name) == key
        })
        // One purchase is spelled differently, so the store has two merchants and the list counts only one of them.
        ledger.transactions[moved].merchantName = "Juniper Kitchens"
        let changed = Insights(ledger: ledger, netWorthDays: ins.netWorthDays, today: ins.today)
        let mine = changed.summary.merchantCandidates(in: nil).filter { MerchantMatch.key($0.name) == key }
        try #require(mine.count == 2)
        let kept = try #require(mine.max { $0.cents < $1.cents })
        let other = try #require(changed.summary.merchantCandidates(in: Self.november)
            .first { MerchantMatch.key($0.name) != key && $0.cents > 0 })
        let qs = try await Self.questions(changed, matcher: Self.counting([kept.key, other.key]))
        let kind = try #require(QuestionKind.named("spendCompare"))
        var r = Reading()
        r.period = Period(range: Self.november, words: "in November")
        r.things = [.list(phrase: "dinner", title: "Dinner"), .store("Juniper Kitchen")]
        let a = try #require(await qs.answer(kind, r))
        #expect(a.text.contains("Some purchases are in both, so they aren't added together."), "\(a.text)")
        #expect(!a.text.contains("One is part of the other"), "\(a.text)")
    }

    @Test func aSideWithNoPurchasesIsAddedWithoutSayingTheyOverlap() async throws {
        let qs = try await Self.questions()
        let dining = Thing.category("dining"), nowhere = Thing.store("Nowhere Cafe")
        let all = qs.spent(dining, Self.november).cents
        try #require(all > 0 && qs.spent(nowhere, Self.november).cents == 0)
        let kind = try #require(QuestionKind.named("spendCompare"))
        var r = Reading()
        r.period = Period(range: Self.november, words: "in November")
        r.things = [dining, nowhere]
        let a = try #require(await qs.answer(kind, r))
        #expect(a.text.contains("\(Self.money(all)) together.") && !a.text.contains("aren't added together"), "\(a.text)")
        #expect(a.figures.contains(all))
    }

    // MARK: m1, m2: bills and refunds

    @Test func recurringListsAddUpToTheirMonthlyTotals() async throws {
        let ins = try await AskWorld.mixed()
        let qs = try await Self.questions(ins)
        let subs = try await Self.answer(qs, "subscriptions")
        // The monthly ones add up to the monthly total; the yearly one is said at its own price, apart, and isn't
        // folded into the month.
        let yearly = try #require(qs.k.activeOut.first { $0.merchant == "Stonebridge Cloud" })
        let monthly = qs.k.subsMonthly - qs.k.monthly(yearly)
        #expect(subs.text.contains("Paid monthly, \(Self.money(monthly)) a month: "), "\(subs.text)")
        #expect(Self.sum(Self.between(subs.text, "a month: ", ". Paid less often")) == monthly, "\(subs.text)")
        #expect(subs.text.contains("Paid less often: Stonebridge Cloud $120.00 a year (next Jun 20)."), "\(subs.text)")
        #expect(subs.text.hasSuffix("In all \(Self.money(monthly * 12 + 12_000)) a year."), "\(subs.text)")
        #expect(!subs.text.contains("$10.00"), "\(subs.text)")
        // Bills take the subscriptions too, each list adding up to its monthly figure; the yearly one is apart.
        let bills = try await Self.answer(qs, "billsTotal")
        #expect(Self.sum(Self.between(bills.text, "a month (", "), and subscriptions")) == qs.k.billsMonthly, "\(bills.text)")
        #expect(Self.sum(Self.between(bills.text, "and subscriptions \(Self.money(monthly)) (", "):")) == monthly, "\(bills.text)")
        #expect(bills.text.contains(": \(Self.money(qs.k.billsMonthly + monthly)) a month in all."), "\(bills.text)")
        #expect(bills.text.hasSuffix("Not in that total, paid less often: Stonebridge Cloud $120.00 a year (next Jun 20)."), "\(bills.text)")
        // A yearly bill among the bills is apart in the same way.
        var ledger = ins.ledger
        let vault = try #require(ledger.recurring.firstIndex { $0.id == "strm_vault" })
        ledger.recurring[vault].isSubscription = false
        let b2 = Questions(data: AskData(insights: Insights(ledger: ledger, netWorthDays: ins.netWorthDays, today: ins.today)))
        let again = try await Self.answer(b2, "billsTotal")
        #expect(Self.sum(Self.between(again.text, "a month (", "), and subscriptions")) == b2.k.billsMonthly - b2.k.monthly(yearly), "\(again.text)")
        #expect(again.text.hasSuffix("Not in that total, paid less often: Stonebridge Cloud $120.00 a year (next Jun 20)."), "\(again.text)")
    }

    @Test func recurringCompareComparesLikeWithLike() async throws {
        let qs = try await Self.questions()
        let kind = try #require(QuestionKind.named("recurringCompare"))
        var r = try #require(await qs.defaultReading(kind))
        let vault = try #require(qs.k.activeOut.first { $0.merchant == "Stonebridge Cloud" })
        let fiber = try #require(qs.k.activeOut.first { $0.merchant == "Skyline Fiber" })
        r.streams = [vault, fiber]
        let a = try #require(await qs.answer(kind, r))
        #expect(a.text.hasPrefix("Stonebridge Cloud is $120.00 (billed yearly, about $10.00 a month), next due Jun 20; Skyline Fiber is $65.00, next due"), "\(a.text)")
        // The yearly price isn't weighed against the monthly one: Skyline is bigger a month, by 65 - 10.
        #expect(a.text.hasSuffix("Skyline Fiber is the bigger one a month, by $55.00."), "\(a.text)")
        // Two monthly bills read as they always did.
        r.streams = [fiber, try #require(qs.k.activeOut.first { $0.merchant == "Tempo Mobile" })]
        let b = try #require(await qs.answer(kind, r))
        #expect(b.text.hasSuffix("Skyline Fiber is the bigger one, by $20.00."), "\(b.text)")
    }

    @Test func spendByCategorySaysWhenRefundsTookACategoryBelowZero() async throws {
        let ins = try await AskWorld.mixed()
        let qs = try await Self.questions(ins)
        let a = try await Self.answer(qs, "spendByCategory") { $0.period = Period(range: Self.december, words: "this month") }
        let cats = ins.summary.spendingByCategory(range: Self.december)
        let negative = cats.filter { $0.value < 0 }
        try #require(negative.count == 1)
        let back = -(negative.values.first ?? 0)
        #expect(a.text.contains("Less \(Self.money(back)) in refunds in Entertainment, where refunds were more than spending."), "\(a.text)")
        // The list less the refunds is the total.
        let total = ins.summary.totalSpending(range: Self.december)
        let listed = Self.between(a.text, "By category: ", ". Less ")
        #expect(listed.components(separatedBy: "%)").dropLast().map { Self.sum($0) }.reduce(0, +) - back == total, "\(a.text)")
        #expect(a.text.hasPrefix("You spent \(Self.money(total)) this month."))
        // No refund below zero: no line.
        let nov = try await Self.answer(qs, "spendByCategory") { $0.period = Period(range: Self.november, words: "in November") }
        #expect(!nov.text.contains("Less"))
    }

    // In December the $250 theater refund is more than Entertainment's one purchase (Streamflix, $15.49): the category
    // is $234.51 below zero this month and $181.55 below this year. Lakeside Theater has the refund and no purchase.
    static let entertainment = Thing.category("entertainment")
    static let theater = Thing.store("Lakeside Theater")
    static let thisMonth = Period(range: december, words: "this month")

    @Test func spendOnAThingRefundsTookBelowZeroSaysWhatCameBack() async throws {
        let qs = try await Self.questions()
        let month = try await Self.answer(qs, "spendOn") { $0.things = [Self.entertainment]; $0.period = Self.thisMonth }
        #expect(month.text == "You got back $234.51 more than you spent on Entertainment this month: refunds were more than your 1 purchase.")
        #expect(month.figures == [23_451])
        // No period: this month and this year, each said as what came back.
        let both = try await Self.answer(qs, "spendOn") { $0.things = [Self.entertainment]; $0.period = nil }
        #expect(both.text == "You got back $234.51 more than you spent on Entertainment this month and got back $181.55 more than you spent this year (5 purchases).")
        #expect(both.figures == [23_451, 18_155])
        // A refund and no purchase: nothing was spent there.
        let store = try await Self.answer(qs, "spendOn") { $0.things = [Self.theater]; $0.period = Self.thisMonth }
        #expect(store.text == "You didn't spend anything at Lakeside Theater this month, and got $250.00 back in refunds.")
        #expect(store.figures == [25_000])
    }

    @Test func purchaseCountForAThingRefundsTookBelowZeroSaysWhatCameBack() async throws {
        let qs = try await Self.questions()
        let ent = try await Self.answer(qs, "purchaseCount") { $0.things = [Self.entertainment]; $0.period = Self.thisMonth }
        #expect(ent.text == "You made 1 purchase on Entertainment this month, but refunds were $234.51 more than you spent.")
        #expect(ent.figures == [23_451])
        let store = try await Self.answer(qs, "purchaseCount") { $0.things = [Self.theater]; $0.period = Self.thisMonth }
        #expect(store.text == "You made no purchases at Lakeside Theater this month, and got $250.00 back in refunds.")
        #expect(store.figures == [25_000])
    }

    @Test func spendCompareWithAThingBelowZeroHasNoTotalOrGap() async throws {
        let qs = try await Self.questions()
        // Not "-$105.47 together", and not "by $363.55", a gap that counts the refund as dining spending.
        let two = try await Self.answer(qs, "spendCompare") { $0.things = [Self.entertainment, .category("dining")]; $0.period = Self.thisMonth }
        #expect(two.text == "You got back $234.51 more than you spent on Entertainment and spent $129.04 on Drinks & dining this month. Drinks & dining is where you spent more.")
        #expect(two.figures == [23_451, 12_904])
        #expect(two.list == nil)
        let three = try await Self.answer(qs, "spendCompare") { $0.things = [Self.entertainment, .category("dining"), .category("shopping")]; $0.period = Self.thisMonth }
        #expect(three.text == "You got back $234.51 more than you spent on Entertainment, spent $129.04 on Drinks & dining and spent $407.82 on Shopping this month. Shopping is where you spent more.")
        let list = try #require(three.list)
        #expect(list.lead == "This month:")
        #expect(list.rows == [AnswerRow(label: "Entertainment", cents: 23_451, detail: "more back than spent"),
                              AnswerRow(label: "Drinks & dining", cents: 12_904), AnswerRow(label: "Shopping", cents: 40_782)])
        #expect(list.after == "Shopping is where you spent more.")
        #expect(AnswerListTests.amounts(list) == AnswerCheck.amounts(in: three.text).sorted())
    }

    @Test func monthCompareWithAMonthBelowZeroSaysWhatCameBack() async throws {
        let qs = try await Self.questions()
        let months = [MonthKey(year: 2026, month: 12), MonthKey(year: 2026, month: 11)]
        // Not "You spent -$234.51 ...: $260.99 less."
        let one = try await Self.answer(qs, "monthCompare") { $0.things = [Self.entertainment]; $0.months = months }
        #expect(one.text == "You got back $234.51 more than you spent on Entertainment in December so far and spent $26.48 in November.")
        #expect(one.figures == [23_451, 2_648])
        let two = try await Self.answer(qs, "monthCompare") { $0.things = [Self.entertainment, .category("dining")]; $0.months = months }
        let head = "You got back $105.47 more than you spent on Entertainment and Drinks & dining in December so far and spent $640.34 in November."
        #expect(two.text == head + " Entertainment $234.51 more back than spent against $26.48; Drinks & dining $129.04 against $613.86.")
        let list = try #require(two.list)
        #expect(list.lead == head + " By thing:")
        #expect(list.rows == [AnswerRow(label: "Entertainment", cents: 23_451, detail: "more back than spent, against $26.48 in November"),
                              AnswerRow(label: "Drinks & dining", cents: 12_904, detail: "against $613.86 in November")])
        #expect(AnswerListTests.amounts(list) == AnswerCheck.amounts(in: two.text).sorted())
    }

    // MARK: m10, m14: how places were picked

    @Test func placesSayHowTheyWerePickedAndWhoCanChangeThem() async throws {
        let ins = try await AskWorld.mixed()
        let two = Array(Self.placesInBothMonths(ins).prefix(2))
        let kind = try #require(QuestionKind.named("spendOn"))
        var r = Reading()
        r.things = [Self.coffee]
        r.period = Period(range: Self.november, words: "in November")
        let words = try await Self.questions(ins, matcher: Self.counting(Set(two.map(\.key))))
        let byWords = try #require(await words.answer(kind, r))
        #expect(byWords.text.contains("These places were picked automatically. Check places to change them."), "\(byWords.text)")
        #expect(!byWords.text.contains("by AI"))
        let model = try await Self.questions(ins, matcher: Self.counting(Set(two.map(\.key)), byModel: true))
        let byAI = try #require(await model.answer(kind, r))
        #expect(byAI.text.contains("These places were picked by AI. Check places to change them."))
        // The CLI and Siri have no such button: they say where places are chosen.
        let outcome = TypedOutcome.answered(kind, r, byWords, unsure: false)
        for said in [outcome.printed(words), outcome.spoken(words)] {
            #expect(!said.contains("Check places"), "\(said)")
            #expect(said.contains(AskResult.choosePlaces), "\(said)")
        }
        // And a list that hasn't been checked is "the" list, not "yours".
        r.period = Period(range: DayRange(DayKey(2026, 12, 1), DayKey(2026, 12, 2)), words: "in early December")
        let none = try await Self.questions(ins, matcher: Self.counting([]))
        #expect(try #require(await none.answer(kind, r)).text.contains("No places on the coffee list had spending in that time."))
        let saved = try await Self.questions(ins, matcher: PlaceListAnswerTests.Fixed(counted: [], reviewed: true))
        #expect(try #require(await saved.answer(kind, r)).text.contains("No places on your coffee list had spending in that time."))
    }

    static let coffee = Thing.list(phrase: "coffee", title: "Coffee")

    @Test func aMatchByModelVerdictsIsSaidByModel() {
        var cache = MerchantMatchCache()
        let candidates = [MerchantCandidate(key: "corner bean", name: "Corner Bean Coffee", count: 2, cents: 500)]
        #expect(!cache.match("coffee", candidates).byModel)
        cache.record("coffee", ["corner bean": true])
        #expect(cache.match("coffee", candidates).byModel)
    }

    // MARK: The guard: every list adds up to its total

    /// Every answer that lists items next to a total, run on the mixed world: what is listed adds up to exactly what
    /// the total says. This is what would have caught the cards total with loans in it, the net worth parts that left
    /// out a house, bills listed by yearly price under a monthly total, and purchases that counted payroll.
    @Test func everyListedAnswerAddsUpToItsTotal() async throws {
        let ins = try await AskWorld.mixed()
        let qs = try await Self.questions(ins)
        var checked: [String] = []

        // spendCompare: the two add up to "together".
        let compare = try await Self.answer(qs, "spendCompare") { r in
            r.things = [.category("dining"), .category("shopping")]
            r.period = Period(range: Self.november, words: "in November")
        }
        let nums = AnswerCheck.amounts(in: compare.text)
        #expect(nums[0] + nums[1] == nums[2], "spendCompare: \(compare.text)")
        checked.append("spendCompare")

        // spendByCategory, with the refund month and without: the listed, less refunds, are the total.
        for (range, words) in [(Self.december, "this month"), (Self.november, "in November")] {
            let a = try await Self.answer(qs, "spendByCategory") { $0.period = Period(range: range, words: words) }
            let total = AnswerCheck.amounts(in: a.text)[0]
            let listed = a.text.components(separatedBy: "By category: ")[1].components(separatedBy: ". Less ")[0]
            let back = a.text.contains("Less ") ? Self.sum(a.text.components(separatedBy: "Less ")[1].components(separatedBy: " in refunds")[0]) : 0
            let items = listed.components(separatedBy: "%)").dropLast().map { Self.sum($0) }.reduce(0, +)
            #expect(items - back == total, "spendByCategory \(words): \(a.text)")
        }
        checked.append("spendByCategory")

        // incomeIn: the types add up to what came in.
        let income = try await Self.answer(qs, "incomeIn")
        let inc = AnswerCheck.amounts(in: income.text)
        #expect(inc.dropFirst().reduce(0, +) == inc[0], "incomeIn: \(income.text)")
        checked.append("incomeIn")

        // bigPurchases: the count and total are of the purchases; all of them listed add up.
        let big = try await Self.answer(qs, "bigPurchases") { r in
            r.amount = 20_000
            r.period = Period(range: Self.december, words: "this month")
        }
        let purchases = ins.countedRows.filter { $0.flow == .spending && $0.txn.amountCents >= 20_000 && Self.december.contains($0.txn.day) }
        #expect(purchases.count <= 3)
        #expect(Self.sum(big.text.components(separatedBy: "recent:")[1]) == AnswerCheck.amounts(in: big.text)[1], "bigPurchases: \(big.text)")
        #expect(purchases.reduce(Cents(0)) { $0 + $1.txn.amountCents } == AnswerCheck.amounts(in: big.text)[1])
        checked.append("bigPurchases")

        // cardDebt: the cards add up to what's owed.
        let debt = try await Self.answer(qs, "cardDebt")
        let d = AnswerCheck.amounts(in: debt.text)
        #expect(d.dropFirst().reduce(0, +) == d[0], "cardDebt: \(debt.text)")
        checked.append("cardDebt")

        // netWorth and allBalances: assets less what's owed is net worth, and what is listed is what is counted.
        let nw = try await Self.answer(qs, "netWorth")
        let nwParts = nw.text.components(separatedBy: ": ")[1].components(separatedBy: ", less ")
        #expect(Self.sum(nwParts[0]) - Self.sum(nwParts[1]) == ins.netWorthCents, "netWorth: \(nw.text)")
        let balances = try await Self.answer(qs, "allBalances")
        let listed = Self.between(balances.text, "Your accounts: ", ". In all: ")
        let liabilities = Set(ins.ledger.accounts.filter { $0.kind.isLiability }.map(\.name))
        let net = listed.components(separatedBy: ", ").reduce(Cents(0)) { acc, item in
            acc + (liabilities.contains(item.components(separatedBy: " $")[0]) ? -Self.sum(item) : Self.sum(item))
        }
        #expect(net == ins.netWorthCents, "allBalances: \(balances.text)")
        checked += ["netWorth", "allBalances"]

        // subscriptions and billsTotal: each list at monthly amounts adds up to its monthly total (a yearly one is apart).
        let subs = try await Self.answer(qs, "subscriptions")
        let monthlySubs = try #require(AnswerCheck.amounts(in: Self.between(subs.text, "Paid monthly, ", " a month:")).first, "subscriptions: \(subs.text)")
        #expect(Self.sum(Self.between(subs.text, "a month: ", ". Paid less often")) == monthlySubs, "subscriptions: \(subs.text)")
        let bills = try await Self.answer(qs, "billsTotal")
        #expect(Self.sum(Self.between(bills.text, "a month (", "), and subscriptions")) == qs.k.billsMonthly, "billsTotal: \(bills.text)")
        checked += ["subscriptions", "billsTotal"]

        // upcoming and cardPayment: what is listed adds up to the total.
        let upcoming = try await Self.answer(qs, "upcoming")
        let up = AnswerCheck.amounts(in: upcoming.text)
        #expect(up.dropFirst().reduce(0, +) == up[0], "upcoming: \(upcoming.text)")
        let payments = try await Self.answer(qs, "cardPayment")
        let pay = AnswerCheck.amounts(in: payments.text)
        #expect(pay.dropLast().reduce(0, +) == pay.last, "cardPayment: \(payments.text)")
        checked += ["upcoming", "cardPayment"]

        // payFrom: what's paid adds up, and what's left is what it has less that.
        let from = try await Self.answer(qs, "payFrom") { $0.streams = Array(qs.k.activeOut.sorted { $0.merchant < $1.merchant }.prefix(2)) }
        let f = AnswerCheck.amounts(in: from.text)
        try #require(f.count == 5, "payFrom: \(from.text)")
        #expect(f[1] + f[2] == f[3] && f[0] - f[3] == f[4], "payFrom: \(from.text)")
        checked.append("payFrom")

        // monthCompare by two things: each month's things add up to that month's total.
        let months = try await Self.answer(qs, "monthCompare") { r in
            r.things = [.category("dining"), .category("shopping")]
            r.months = [MonthKey(year: 2026, month: 11), MonthKey(year: 2026, month: 10)]
        }
        let m = AnswerCheck.amounts(in: months.text)
        #expect(m[3] + m[5] == m[0] && m[4] + m[6] == m[1], "monthCompare: \(months.text)")
        checked.append("monthCompare")

        // A place list: the places named add up to the place figure (all five or fewer are named).
        let places = Array(Self.placesInBothMonths(ins).prefix(3))
        let listed2 = try await Self.questions(ins, matcher: Self.counting(Set(places.map(\.key))))
        let spend = try await Self.answer(listed2, "spendOn") { r in
            r.things = [Self.coffee]
            r.period = Period(range: Self.november, words: "in November")
        }
        let named = Self.between(spend.text, "Places counted for coffee: ", ". These places")
        #expect(Self.sum(named) == AnswerCheck.amounts(in: spend.text)[0], "spendOn places: \(spend.text)")
        checked.append("spendOn")

        #expect(checked.count == 14, "\(checked)")
    }
}

import Foundation
import Testing
@testable import MoneyCore

private let today = DayKey(2026, 12, 6) // a Sunday

private func row(_ id: String, _ day: DayKey, _ cents: Cents, _ merchant: String, _ cat: CategoryID = .dining,
                 flow: FlowClass = .spending, note: String? = nil, account: String = "chk",
                 user: CategoryID? = nil, source: CategorySource = .plaid) -> ClassifiedTransaction {
    let t = Transaction(id: id, accountID: account, day: day, amountCents: cents, name: merchant.uppercased() + " #123",
                        merchantName: merchant, categoryID: cat, categorySource: source, userCategoryID: user, note: note)
    return ClassifiedTransaction(txn: t, flow: flow, categoryID: cat)
}

private let rows: [ClassifiedTransaction] = [
    row("1", DayKey(2026, 12, 2), 650, "Blue Bottle"),
    row("2", DayKey(2026, 11, 20), 1450, "Blue Bottle"),
    row("3", DayKey(2026, 11, 5), 8_999, "Amazon", .shopping, note: "desk lamp"),
    row("4", DayKey(2026, 11, 7), -2_500, "Amazon", .shopping),
    row("5", DayKey(2026, 10, 15), 4_200, "Uber Eats"),
    row("6", DayKey(2026, 10, 16), 1_800, "Uber", .transport),
    row("7", DayKey(2026, 11, 30), -350_000, "Acme Payroll", .salary, flow: .income),
    row("8", DayKey(2026, 11, 30), 100_000, "Transfer to savings", .transfer, flow: .internalTransfer),
]

private func name(_ id: CategoryID) -> String { Category.seed.first { $0.id == id }?.name ?? id.rawValue }
private func run(_ q: TransactionQuery) -> [String] {
    TransactionSearch.run(q, rows: rows, today: today, categoryName: name).rows.map(\.txn.id)
}
private func parse(_ s: String) -> TransactionQuery { QueryParser.parse(s, today: today, categories: Category.seed) }

@Suite struct QueryPeriodTests {
    @Test func namedPeriodsResolve() {
        #expect(QueryPeriod.thisMonth.range(today: today) == DayRange(DayKey(2026, 12, 1), today))
        #expect(QueryPeriod.lastMonth.range(today: today) == DayRange(DayKey(2026, 11, 1), DayKey(2026, 11, 30)))
        #expect(QueryPeriod.thisWeek.range(today: today) == DayRange(today, today))
        #expect(QueryPeriod.lastWeek.range(today: today) == DayRange(DayKey(2026, 11, 29), DayKey(2026, 12, 5)))
        #expect(QueryPeriod.lastDays(7).range(today: today) == DayRange(DayKey(2026, 11, 30), today))
        #expect(QueryPeriod.month(MonthKey(year: 2026, month: 12)).range(today: today)?.end == today)
    }

    @Test func monthWithoutYearMeansMostRecent() {
        #expect(QueryPeriod.recentMonth(11, today: today) == MonthKey(year: 2026, month: 11))
        #expect(QueryPeriod.recentMonth(12, today: today) == MonthKey(year: 2026, month: 12))
        #expect(QueryPeriod.recentMonth(12, today: DayKey(2027, 1, 3)) == MonthKey(year: 2026, month: 12))
    }
}

@Suite struct TransactionSearchTests {
    @Test func textMatchesMerchantNoteAndCategory() {
        #expect(run(TransactionQuery(text: "blue bottle")) == ["1", "2"])
        #expect(run(TransactionQuery(text: "lamp")) == ["3"])
        #expect(run(TransactionQuery(text: "shopping")) == ["4", "3"])
        #expect(run(TransactionQuery(text: "uber")) == ["6", "5"])
        #expect(run(TransactionQuery(text: "uber eats")) == ["5"])
    }

    @Test func filtersCombine() {
        let q = TransactionQuery(categoryIDs: [.dining], minCents: 1000, period: .lastDays(30))
        #expect(run(q) == ["2"])
        #expect(run(TransactionQuery(direction: .refunds)) == ["4"])
        #expect(run(TransactionQuery(direction: .income)) == ["7"])
        #expect(run(TransactionQuery(direction: .spending)).contains("8") == false)
    }

    @Test func totalsNetRefundsAndSeparateIncome() {
        let r = TransactionSearch.run(TransactionQuery(period: .lastMonth), rows: rows, today: today, categoryName: name)
        #expect(r.spendingCents == 1450 + 8_999 - 2_500)
        #expect(r.incomeCents == 350_000)
        #expect(r.count == 5)
    }
}

@Suite struct QueryParserTests {
    @Test func amountsAndPeriods() {
        let q = parse("coffee over $5 last month")
        #expect(q.text == "coffee")
        #expect(q.minCents == 501)
        #expect(q.period == .lastMonth)

        let b = parse("amazon between $20 and $100 in november")
        #expect(b.text == "amazon")
        #expect(b.minCents == 2000 && b.maxCents == 10_000)
        #expect(b.period == .month(MonthKey(year: 2026, month: 11)))

        let u = parse("under 15 dollars this week")
        #expect(u.maxCents == 1499 && u.period == .thisWeek && u.text.isEmpty)

        let exact = parse("$89.99")
        #expect(exact.minCents == 8999 && exact.maxCents == 8999)
        let whole = parse("$42")
        #expect(whole.minCents == 4200 && whole.maxCents == 4299)
    }

    @Test func categoriesAndDirection() {
        let q = parse("how much did I spend on restaurants in the last 30 days")
        #expect(q.categoryIDs == [.dining])
        #expect(q.direction == .spending)
        #expect(q.period == .lastDays(30))
        #expect(q.text.isEmpty)

        #expect(parse("drinks & dining").categoryIDs == [.dining])
        #expect(parse("groceries and travel").categoryIDs.sorted() == [.groceries, .travel].sorted())
        #expect(parse("refunds from amazon").direction == .refunds)
        #expect(parse("paychecks 2025").period == .year(2025))
        #expect(parse("other uber").categoryIDs.isEmpty)
    }

    @Test func parsedQueryFindsRows() {
        #expect(run(parse("blue bottle over $10")) == ["2"])
        #expect(run(parse("shopping last month")) == ["4", "3"])
        #expect(run(parse("refunds")) == ["4"])
    }
}

@Suite struct MerchantDirectoryTests {
    @Test func groupsByNormalizedMerchant() {
        let all = MerchantDirectory.build(rows: rows)
        #expect(all.contains { $0.id.contains("transfer") } == false)
        let amazon = all.first { $0.name == "Amazon" }!
        #expect(amazon.count == 2)
        #expect(amazon.spendingCents == 8_999 - 2_500)
        #expect(amazon.lastDay == DayKey(2026, 11, 7))
        #expect(amazon.categoryID == .shopping)
        let blue = all.first { $0.name == "Blue Bottle" }!
        #expect(blue.typicalCents == 1450)
        #expect(all.first?.name == "Acme Payroll") // biggest money moved first
    }

    @Test func searchAndMonthly() {
        let all = MerchantDirectory.build(rows: rows)
        #expect(MerchantDirectory.search(all, text: "ub").map(\.name).sorted() == ["Uber", "Uber Eats"])
        let key = all.first { $0.name == "Blue Bottle" }!.id
        let months = MerchantDirectory.monthly(for: key, in: rows, today: today, months: 3)
        #expect(months.map(\.spendingCents) == [0, 1450, 650])
        #expect(MerchantDirectory.rows(for: key, in: rows).map(\.txn.id) == ["1", "2"])
    }
}

@Suite struct RuleToolsTests {
    @Test func specificRulesGetLowerPriority() {
        let eats = RulePriority.suggested(kind: .merchantContains, value: "uber eats")
        let uber = RulePriority.suggested(kind: .merchantContains, value: "uber")
        #expect(eats < uber)
        #expect(RulePriority.suggested(kind: .merchantEquals, value: "x") < eats)
    }

    @Test func previewCountsChangesAndShadowing() {
        let rule = Rule(matchKind: .merchantContains, matchValue: "uber", categoryID: .transport, priority: 66)
        let impact = RulePreview.impact(of: rule, rows: rows, existing: [])
        #expect(impact.matched == 2)
        #expect(impact.changed == 1) // Uber Eats moves; Uber is already transport
        #expect(impact.samples.first?.id == "6")

        let eats = Rule(matchKind: .merchantContains, matchValue: "uber eats", categoryID: .dining, priority: 62)
        let shadowed = RulePreview.impact(of: rule, rows: rows, existing: [eats])
        #expect(shadowed.shadowed == 1 && shadowed.changed == 0)
    }

    /// A row categorized by hand keeps its category, so it matches but counts as set by hand, not as changed, even
    /// when a stronger rule also matches it.
    @Test func previewCountsHandSetRowsApart() {
        let rule = Rule(matchKind: .merchantContains, matchValue: "blue bottle", categoryID: .groceries, priority: 60)
        let handSet = rows.map { r in r.txn.id == "1" ? row("1", r.txn.day, r.txn.amountCents, "Blue Bottle", .gifts, user: .gifts, source: .user) : r }
        let impact = RulePreview.impact(of: rule, rows: handSet, existing: [])
        #expect(impact.matched == 2 && impact.changed == 1 && impact.handSet == 1 && impact.shadowed == 0)
        let stronger = Rule(matchKind: .merchantContains, matchValue: "bottle", categoryID: .dining, priority: 50)
        let both = RulePreview.impact(of: rule, rows: handSet, existing: [stronger])
        #expect(both.matched == 2 && both.changed == 0 && both.handSet == 1 && both.shadowed == 1)
    }

    /// Between rules of equal priority the preview names the winner `Categorizer` picks (the lower id), whichever order
    /// the rules are listed in, so "changes N" is what saving does. The Rules screen lists them in `order`, so the one
    /// listed higher is that winner, even when its text sorts after the other's.
    @Test func previewAndCategorizerAgreeOnATie() throws {
        let low = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let high = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let uber = Rule(id: low, matchKind: .merchantContains, matchValue: "uber", categoryID: .travel, priority: 60)
        let eats = Rule(id: high, matchKind: .merchantContains, matchValue: "uber eats", categoryID: .gifts, priority: 60)
        let txn = try #require(rows.first { $0.txn.id == "5" }).txn
        for listed in [[uber, eats], [eats, uber]] {
            let result = Categorizer.categorize([txn], rules: listed, merchantMap: [])
            #expect(result.assignments[txn.id]?.0 == .travel)
            #expect(Categorizer.winningRule(listed, for: txn)?.id == low)
            #expect(Categorizer.order(listed).map(\.id) == [low, high])
        }
        let eatsFirst = Rule(id: low, matchKind: .merchantContains, matchValue: "uber eats", categoryID: .gifts, priority: 60)
        let uberSecond = Rule(id: high, matchKind: .merchantContains, matchValue: "uber", categoryID: .travel, priority: 60)
        let listed = Categorizer.order([uberSecond, eatsFirst])
        #expect(listed.first { Categorizer.matches($0, txn) }?.id == Categorizer.winningRule(listed, for: txn)?.id)
        #expect(Categorizer.winningRule(listed, for: txn)?.id == low)
        let winner = RulePreview.impact(of: uber, rows: rows.filter { $0.txn.id == "5" }, existing: [eats])
        #expect(winner.changed == 1 && winner.shadowed == 0)
        let loser = RulePreview.impact(of: eats, rows: rows.filter { $0.txn.id == "5" }, existing: [uber])
        #expect(loser.changed == 0 && loser.shadowed == 1)
    }

    @Test func describesConditions() {
        let amount = Rule(matchKind: .amountRange, matchValue: "1000...2000", categoryID: .other)
        #expect(RuleDescriber.condition(amount, accountName: { $0 }) == "Amount from $10.00 to $20.00")
        #expect(RuleDescriber.pfcLabel("FOOD_AND_DRINK_COFFEE") == "Food and drink coffee")
        let acct = Rule(matchKind: .account, matchValue: "chk", categoryID: .work)
        #expect(RuleDescriber.condition(acct, accountName: { _ in "Northwind Checking" }) == "Account is Northwind Checking")
    }

    @Test func suggestsRulesFromRepeatedEdits() {
        var txns = rows.map(\.txn)
        txns[0].userCategoryID = .groceries
        txns[1].userCategoryID = .groceries
        txns[4].userCategoryID = .travel // only one edit: not enough
        let s = RuleSuggester.suggest(transactions: txns, rules: [])
        #expect(s.count == 1)
        #expect(s[0].rule.matchValue == "blue bottle" && s[0].rule.categoryID == .groceries && s[0].count == 2)

        let covered = RuleSuggester.suggest(transactions: txns, rules: [s[0].rule])
        #expect(covered.isEmpty)

        txns[1].userCategoryID = .dining // conflicting edits: no suggestion
        #expect(RuleSuggester.suggest(transactions: txns, rules: []).isEmpty)
    }

    @Test func validatorRejectsBadProposals() {
        let cats = Category.seed
        let ok = RuleValidator.make(kind: .merchantContains, value: "SQ *Uber Eats", categoryID: .dining, categories: cats)
        #expect(ok?.matchValue == "uber eats")
        #expect(RuleValidator.make(kind: .merchantEquals, value: " ", categoryID: .dining, categories: cats) == nil)
        #expect(RuleValidator.make(kind: .merchantEquals, value: "uber", categoryID: "made_up", categories: cats) == nil)
        #expect(RuleValidator.make(kind: .merchantEquals, value: "uber", categoryID: .uncategorized, categories: cats) == nil)
        let amt = RuleValidator.make(kind: .amountRange, value: "", minDollars: 2000, maxDollars: nil, categoryID: .household, categories: cats)
        #expect(amt?.matchValue == "200000...100000000")
        #expect(RuleValidator.make(kind: .amountRange, value: "", categoryID: .household, categories: cats) == nil)
        // An amount nothing can count is refused, never converted.
        for dollars in [1e300, -1e300, .infinity, .nan] {
            #expect(RuleValidator.make(kind: .amountRange, value: "", minDollars: 10, maxDollars: dollars,
                                       categoryID: .household, categories: cats) == nil)
            #expect(RuleValidator.make(kind: .amountRange, value: "", minDollars: dollars, maxDollars: nil,
                                       categoryID: .household, categories: cats) == nil)
        }
        #expect(RuleValidator.make(kind: .pfcDetailed, value: "NOT_A_REAL_ONE", categoryID: .dining, categories: cats) == nil)
        let dup = RuleValidator.make(kind: .merchantContains, value: "uber eats", categoryID: .dining, categories: cats,
                                     existing: [ok!])
        #expect(dup == nil)
    }
}

@Suite struct QueryMergeTests {
    private let accounts = [Account(id: "card", itemID: "i", name: "Granite Card", mask: "1177", kind: .credit, currency: "USD")]

    @Test func parserWinsOnExactPartsAndModelGuessesNeedGrounding() {
        let request = "coffee over $5 last month"
        let parsed = parse(request)
        let model = TransactionQuery(text: "coffee", categoryIDs: [.dining], accountIDs: ["card"], period: .lastMonth)
        let q = QueryMerge.combine(parsed: parsed, model: model, request: request, accounts: accounts)
        #expect(q.text == "coffee")
        #expect(q.minCents == 501)
        #expect(q.categoryIDs.isEmpty)   // a merchant search isn't narrowed by a guessed category
        #expect(q.accountIDs.isEmpty)    // the account was never typed
        #expect(q.period == .lastMonth)
    }

    @Test func modelFillsGapsTheParserMissed() {
        let request = "what did I blow at sushi places on my granite card lately"
        let parsed = parse(request)
        let model = TransactionQuery(text: "sushi", categoryIDs: [.dining], accountIDs: ["card"], period: .lastDays(30), direction: .spending)
        let q = QueryMerge.combine(parsed: parsed, model: model, request: request, accounts: accounts)
        #expect(q.text == "sushi")
        #expect(q.accountIDs == ["card"])
        #expect(q.period == .lastDays(30))
        #expect(q.direction == .spending)
    }

    @Test func ungroundedModelWordsAreIgnored() {
        let request = "eating out in november"
        let parsed = parse(request)
        let model = TransactionQuery(text: "restaurant", categoryIDs: [.dining])
        let q = QueryMerge.combine(parsed: parsed, model: model, request: request, accounts: accounts)
        #expect(q.text.isEmpty)
        #expect(q.categoryIDs == [.dining])
        #expect(q.period == .month(MonthKey(year: 2026, month: 11)))
    }
}

@Suite struct RuleClauseParserTests {
    let today = DayKey(2026, 12, 6)

    @Test func readsAmountClauseAmongMerchantClauses() {
        let rules = RuleClauseParser.amountRules(
            in: "Blue Door Tavern is drinks and dining, Parcel Hub is shopping, anything over $2000 is household",
            today: today, categories: Category.seed)
        #expect(rules.count == 1)
        #expect(rules.first?.matchKind == .amountRange)
        #expect(rules.first?.matchValue == "200001...100000000")
        #expect(rules.first?.categoryID == .household)
    }

    @Test func readsRangesAndUpperBounds() {
        let r = RuleClauseParser.amountRules(in: "between $5 and $15 is dining; under $3 is groceries", today: today,
                                             categories: Category.seed)
        #expect(r.map(\.matchValue) == ["500...1500", "0...299"])
        #expect(r.map(\.categoryID) == [.dining, .groceries])
    }

    @Test func skipsClausesWithoutCategoryOrWithMerchant() {
        #expect(RuleClauseParser.amountRules(in: "anything over $50", today: today, categories: Category.seed).isEmpty)
        #expect(RuleClauseParser.amountRules(in: "costco over $100 is groceries", today: today,
                                             categories: Category.seed).isEmpty)
    }
}

@Suite struct AmountLabelTests {
    @Test func openEndedRangesReadNaturally() {
        #expect(RuleDescriber.amountLabel(200_001...100_000_000) == "Amount over $2,000.00")
        #expect(RuleDescriber.amountLabel(5_000...100_000_000) == "Amount $50.00 or more")
        #expect(RuleDescriber.amountLabel(0...299) == "Amount under $3.00")
        #expect(RuleDescriber.amountLabel(0...1_500) == "Amount up to $15.00")
        #expect(RuleDescriber.amountLabel(1_000...2_000) == "Amount from $10.00 to $20.00")
    }
}

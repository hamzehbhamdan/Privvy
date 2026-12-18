import Testing
import Foundation
@testable import MoneyCore

/// Answers that name several things carry a list (a lead, one row per thing, what follows) beside their sentence.
/// The sentence (`text`) never changes: Siri speaks it, the CLI prints it and ask-eval grades it.
@Suite struct AnswerListTests {
    /// Every kind that gets a list when its reading names two or more things with a figure each.
    static let listKinds: Set<String> = [
        "balance", "allBalances", "cardDebt", "netWorth", "spendTotal", "spendCompare", "spendByCategory", "topStores",
        "monthCompare", "monthRank", "bigPurchases", "incomeIn", "incomeAverage", "budgetOver", "budgetPastMonth",
        "subscriptions", "recurringOne", "recurringCompare", "billsTotal", "upcoming", "cardPayment",
    ]

    /// Every recorded reading (typed and tapped) with its answer.
    static func answers(_ qs: Questions) async -> [(id: String, kind: QuestionKind, answer: QuestionAnswer, golden: String)] {
        var out: [(id: String, kind: QuestionKind, answer: QuestionAnswer, golden: String)] = []
        for g in Golden.typed {
            guard let kind = QuestionKind.named(g.type), g.answer != nil else { continue }
            let r = await qs.read(g.normalized, for: kind, fill: QuestionReadingTests.fill(for: g))
            if let a = await qs.answer(kind, r) { out.append((g.id, kind, a, g.answer ?? g.text)) }
        }
        for g in Golden.tap {
            guard let kind = QuestionKind.named(g.type) else { continue }
            let r = await qs.read(g.question, for: kind, fill: nil)
            if let a = await qs.answer(kind, r) { out.append((g.key, kind, a, g.text)) }
        }
        // Readings the recorded ones don't have: two bills named together, and three things compared.
        let bills = qs.k.activeOut.filter { $0.merchant != qs.k.activeOut.first?.merchant }.prefix(1) + qs.k.activeOut.prefix(1)
        var named = Reading()
        named.streams = Array(bills)
        if let kind = QuestionKind.named("recurringOne"), let a = await qs.answer(kind, named) { out.append(("two-bills", kind, a, "")) }
        var three = Reading()
        three.things = qs.s.spendingByCategory(range: qs.k.thisYear).filter { $0.value > 0 }.sorted { $0.value > $1.value }
            .prefix(3).map { .category($0.key) }
        if let kind = QuestionKind.named("spendCompare"), let a = await qs.answer(kind, three) { out.append(("three-things", kind, a, "")) }
        return out
    }

    /// What a list says in dollars: its lead, each row's figure and detail, and what follows. The list and the sentence
    /// have the same amounts: every amount in `text` is in the list, and every amount in the list is in `text`. Their
    /// counts differ only where `text` says an amount twice that a row carries (the card says it once, in the row).
    static func amounts(_ l: AnswerList) -> [Cents] {
        (AnswerCheck.amounts(in: l.lead) + l.rows.flatMap { ($0.cents.map { [abs($0)] } ?? []) + AnswerCheck.amounts(in: $0.detail) }
            + AnswerCheck.amounts(in: l.after)).sorted()
    }

    @Test func aListSaysTheSameFiguresAsTheSentence() async throws {
        let qs = try await QuestionReadingTests.questions()
        var withList = 0
        for (id, kind, a, _) in await Self.answers(qs) {
            guard let list = a.list else { continue }
            withList += 1
            let listed = Self.amounts(list), said = AnswerCheck.amounts(in: a.text)
            let rowFigures = Set(list.rows.compactMap { $0.cents.map(abs) })
            for amount in Set(listed + said) {
                let inList = listed.filter { $0 == amount }.count, inText = said.filter { $0 == amount }.count
                #expect(inList >= 1 && inText >= 1, "\(id) \(kind.id): \(amount) is not in both")
                #expect(inList <= inText, "\(id) \(kind.id): the list says \(amount) more often than the sentence")
                #expect(inList == inText || rowFigures.contains(amount), "\(id) \(kind.id): \(amount) is repeated in the sentence but no row carries it")
            }
            #expect(list.rows.count >= 2, "\(id) \(kind.id): a list names two or more things")
            for row in list.rows {
                #expect(!row.label.isEmpty, "\(id) \(kind.id): a row has no label")
                if let c = row.cents {
                    #expect(a.figures.contains { abs($0) == abs(c) }, "\(id) \(kind.id): \(row.label) \(c) is not in figures")
                }
            }
        }
        #expect(withList > 20, "only \(withList) answers have a list")
    }

    @Test func everyKindThatListsDoesInTheTestData() async throws {
        let qs = try await QuestionReadingTests.questions()
        var listed: Set<String> = []
        for (_, kind, a, _) in await Self.answers(qs) where a.list != nil { listed.insert(kind.id) }
        #expect(Self.listKinds.subtracting(listed).isEmpty, "no list in the test data for \(Self.listKinds.subtracting(listed).sorted())")
        #expect(listed.subtracting(Self.listKinds).isEmpty, "unexpected lists for \(listed.subtracting(Self.listKinds).sorted())")
    }

    @Test func tappedAnswersKeepTheirSentence() async throws {
        let qs = try await QuestionReadingTests.questions()
        for g in Golden.tap {
            guard let kind = QuestionKind.named(g.type) else { continue }
            let r = await qs.read(g.question, for: kind, fill: nil)
            let a = await qs.answer(kind, r)
            #expect(a?.text == g.text, "\(g.key) text")
        }
    }

    @Test func oneThingIsASentence() async throws {
        let qs = try await QuestionReadingTests.questions()
        for (id, kind, a, _) in await Self.answers(qs) {
            // A kind about one thing (or a few unlike ones) never has a list.
            if ["spendOn", "purchaseCount", "spendAverage", "balanceCompare", "budgetLeft", "budgetCategory", "netWorthChange",
                "netWorthHigh", "afford", "runway", "payFrom", "nextPaycheck", "cashFlow", "investments"].contains(kind.id) {
                #expect(a.list == nil, "\(id) \(kind.id)")
            }
        }
    }

    /// A ranked chart of exactly the rows (same labels, amounts and order) says nothing the rows don't: the card draws
    /// share bars on the rows instead.
    @Test func aRankedChartOfTheSameRowsRepeatsThem() {
        let list = AnswerList(lead: "", rows: [AnswerRow(label: "A", cents: 300), AnswerRow(label: "B", cents: 200)])
        let pts = [AskChart.Point(label: "A", cents: 300), AskChart.Point(label: "B", cents: 200)]
        #expect(list.repeats(AskChart(title: "", subtitle: "", style: .ranked, points: pts)))
        #expect(!list.repeats(nil))
        #expect(!list.repeats(AskChart(title: "", subtitle: "", style: .bars, points: pts)))
        #expect(!list.repeats(AskChart(title: "", subtitle: "", style: .ranked, points: pts.reversed())))
        #expect(!list.repeats(AskChart(title: "", subtitle: "", style: .ranked, points: [pts[0], .init(label: "B", cents: 201)])))
        #expect(!list.repeats(AskChart(title: "", subtitle: "", style: .ranked, points: pts + [.init(label: "C", cents: 1)])))
    }

    /// The chart keeps the top rows and adds the rest up as "Other": still nothing the rows don't say.
    @Test func aRankedChartThatAddsUpTheLastRowsRepeatsThem() {
        let list = AnswerList(lead: "", rows: [AnswerRow(label: "A", cents: 300), AnswerRow(label: "B", cents: 200),
                                               AnswerRow(label: "C", cents: 50), AnswerRow(label: "D", cents: 25)])
        let top = [AskChart.Point(label: "A", cents: 300), AskChart.Point(label: "B", cents: 200)]
        #expect(list.repeats(AskChart(title: "", subtitle: "", style: .ranked, points: top + [.init(label: "Other", cents: 75)])))
        #expect(!list.repeats(AskChart(title: "", subtitle: "", style: .ranked, points: top + [.init(label: "Other", cents: 74)])))
        #expect(!list.repeats(AskChart(title: "", subtitle: "", style: .ranked, points: top + [.init(label: "C", cents: 75)])))
    }

    /// With exactly one row past the chart's top 7, the chart still calls that row "Other" (`AskData.ranked`).
    @Test func aRankedChartThatCallsTheLastRowOtherRepeatsThem() {
        let list = AnswerList(lead: "", rows: [AnswerRow(label: "A", cents: 300), AnswerRow(label: "B", cents: 200),
                                               AnswerRow(label: "C", cents: 50)])
        let top = [AskChart.Point(label: "A", cents: 300), AskChart.Point(label: "B", cents: 200)]
        #expect(list.repeats(AskChart(title: "", subtitle: "", style: .ranked, points: top + [.init(label: "Other", cents: 50)])))
        #expect(!list.repeats(AskChart(title: "", subtitle: "", style: .ranked, points: top + [.init(label: "Other", cents: 49)])))
    }

    @Test func whereMyMoneyWentRepeatsItsChartAndOthersDont() async throws {
        let qs = try await QuestionReadingTests.questions()
        for (words, id, repeats) in [("where did my money go in november", "spendByCategory", true),
                                     ("how much did I spend in november", "spendTotal", false)] {
            let kind = try #require(QuestionKind.named(id))
            let a = try #require(await qs.answer(kind, await qs.read(words, for: kind, fill: nil)))
            #expect(try #require(a.list).repeats(a.chart) == repeats, "\(id)")
        }
    }

    @Test func netWorthListsWhatItIsMadeOf() async throws {
        let qs = try await QuestionReadingTests.questions()
        let kind = try #require(QuestionKind.named("netWorth"))
        let a = try #require(await qs.answer(kind, await qs.read("what is my net worth", for: kind, fill: nil)))
        let list = try #require(a.list)
        let p = qs.k.parts
        let want: [(String, Cents, Bool)] = [("Checking", p.cents(.cash), false), ("Savings", p.cents(.savings), false),
                                             ("Investments", p.cents(.investments), false), ("Other assets", qs.k.otherAssets, false),
                                             ("Owed on cards", qs.k.cardsOwed, true), ("Owed on loans", qs.k.loansOwed, true)]
            .filter { $0.1 != 0 || $0.0 == "Checking" || $0.0 == "Savings" || $0.0 == "Investments" || $0.0 == "Owed on cards" }
        #expect(list.rows.map(\.label) == want.map(\.0))
        #expect(list.rows.map(\.cents) == want.map { Optional($0.1) })
        #expect(list.rows.map(\.minus) == want.map(\.2))
        #expect(list.lead == "Your net worth is \(MoneyFormat.string(qs.ins.netWorthCents)):")
        #expect(list.after == "")
        #expect(a.text.hasPrefix(list.lead))
    }

    @Test func allBalancesListsEveryAccountAndSaysTheTotals() async throws {
        let qs = try await QuestionReadingTests.questions()
        let kind = try #require(QuestionKind.named("allBalances"))
        let a = try #require(await qs.answer(kind, await qs.read("what are all my balances", for: kind, fill: nil)))
        let list = try #require(a.list)
        let lines = qs.k.lines(NetWorthParts.Group.Kind.allCases)
        let owed = Set(qs.k.lines([.cards, .loans]).map(\.id))
        // Assets first, then what's owed (with a minus).
        let ordered = lines.filter { !owed.contains($0.id) } + lines.filter { owed.contains($0.id) }
        #expect(list.rows.map(\.label) == ordered.map(\.name))
        #expect(list.rows.map(\.cents) == ordered.map { Optional($0.cents) })
        #expect(list.rows.map(\.minus) == ordered.map { owed.contains($0.id) })
        #expect(list.after.hasPrefix("In all: "))
        #expect(list.after.hasSuffix("Net worth: \(MoneyFormat.string(qs.ins.netWorthCents))."))
        #expect(list.lead == "Your accounts:")
    }

    @Test func spendByCategoryListsCategoriesWithTheirShare() async throws {
        let qs = try await QuestionReadingTests.questions()
        let kind = try #require(QuestionKind.named("spendByCategory"))
        let a = try #require(await qs.answer(kind, await qs.read("where does my money go this year", for: kind, fill: nil)))
        let list = try #require(a.list)
        let range = qs.k.thisYear
        let total = qs.s.totalSpending(range: range)
        let cats = qs.s.spendingByCategory(range: range).filter { $0.value > 0 }.sorted { $0.value > $1.value }
        #expect(list.rows.map(\.label) == cats.map { qs.ins.category($0.key).name })
        #expect(list.rows.map(\.cents) == cats.map { Optional($0.value) })
        #expect(list.rows.map(\.detail) == cats.map { qs.k.pct($0.value, of: total) })
        #expect(list.lead.hasPrefix("You spent \(MoneyFormat.string(total))") && list.lead.hasSuffix("By category:"))
    }

    static let november = DayRange(DayKey(2026, 11, 1), DayKey(2026, 11, 30))

    /// A $250 Entertainment refund in November.
    static let novemberRefund = Transaction(id: "tx_refund_nov", accountID: "acc_granite", day: DayKey(2026, 11, 12), amountCents: -25_000,
                                            name: "Lakeside Theater Refund", merchantName: "Lakeside Theater",
                                            pfcPrimary: "ENTERTAINMENT", categoryID: "entertainment", categorySource: .rule)

    /// A kind's answer for November, with November's transactions replaced by `added`.
    static func inNovember(_ id: String, _ added: [Transaction]) async throws -> QuestionAnswer {
        let qs = try await Self.questions { l in
            l.transactions.removeAll { november.contains($0.day) }
            l.transactions += added
        }
        let kind = try #require(QuestionKind.named(id))
        var r = Reading()
        r.period = Period(range: november, words: "in November")
        return try #require(await qs.answer(kind, r))
    }

    @Test func spendByCategoryInAMonthWithNothingSpentSaysSo() async throws {
        // A fresh install, or a month with nothing in it: no "By category: ." and no list.
        let a = try await Self.inNovember("spendByCategory", [])
        #expect(a.text == "You didn't spend anything in November.")
        #expect(a.list == nil)
    }

    /// A November purchase on the Granite Card.
    static func novemberPurchase(_ id: String, _ cents: Cents, _ merchant: String, _ category: CategoryID, _ pfc: String) -> Transaction {
        Transaction(id: id, accountID: "acc_granite", day: DayKey(2026, 11, 8), amountCents: cents, name: merchant, merchantName: merchant,
                    pfcPrimary: pfc, categoryID: category, categorySource: .rule)
    }
    static let groceries10 = novemberPurchase("tx_nov_groceries", 1_000, "Green Basket", "groceries", "FOOD_AND_DRINK")
    static let shopping5 = novemberPurchase("tx_nov_shopping", 500, "Paper Lane", "shopping", "GENERAL_MERCHANDISE")
    static func theater(_ cents: Cents) -> Transaction { novemberPurchase("tx_nov_theater", cents, "Lakeside Theater", "entertainment", "ENTERTAINMENT") }

    @Test func spendByCategoryWithRefundsAndNoPurchasesSaysNothingWasSpent() async throws {
        // A refund and no purchases: nothing was spent, and the refund is said with where it came back.
        let a = try await Self.inNovember("spendByCategory", [Self.novemberRefund])
        #expect(a.text == "You didn't spend anything in November, and got $250.00 back in refunds in Entertainment.")
        #expect(a.list == nil)
        #expect(a.figures == [25_000])
    }

    @Test func spendByCategoryWithRefundsBiggerThanTheOnlyPurchasesSaysTheyWereMoreThanSpending() async throws {
        // A $20 purchase and a $250 refund in one category: it nets below zero and no category is left to list.
        let a = try await Self.inNovember("spendByCategory", [Self.theater(2_000), Self.novemberRefund])
        #expect(a.text == "Refunds were more than spending in November: you got back $230.00 more than you spent, in Entertainment.")
        #expect(a.list == nil)
        #expect(a.figures == [23_000])
    }

    @Test func spendByCategoryWhenRefundsCancelOutThePurchasesSaysSo() async throws {
        // A purchase refunded in full: $0.00 spent, but not "You didn't spend anything".
        let a = try await Self.inNovember("spendByCategory", [Self.theater(25_000), Self.novemberRefund])
        #expect(a.text == "You spent $0.00 in November: refunds cancelled out your 1 purchase.")
        #expect(a.list == nil)
    }

    @Test func spendByCategoryWhenRefundsTakeTheTotalBelowZeroSaysWhatCameBack() async throws {
        // $15 spent in two categories and $250 back in a third: not "You spent -$235.00", and no share of a total below zero.
        let a = try await Self.inNovember("spendByCategory", [Self.groceries10, Self.shopping5, Self.novemberRefund])
        let refunds = "Less $250.00 in refunds in Entertainment, where refunds were more than spending."
        #expect(a.text == "You got back $235.00 more than you spent in November. By category: Groceries $10.00, Shopping $5.00. " + refunds)
        let list = try #require(a.list)
        #expect(list.lead == "You got back $235.00 more than you spent in November. By category:")
        #expect(list.rows == [AnswerRow(label: "Groceries", cents: 1_000), AnswerRow(label: "Shopping", cents: 500)])
        #expect(list.after == refunds)
        #expect(a.figures == [23_500, 1_000, 500, 25_000])
    }

    @Test func spendTotalInAMonthWithNothingSpentSaysSo() async throws {
        // Not "You spent $0.00 in November, across 0 purchases."
        let a = try await Self.inNovember("spendTotal", [])
        #expect(a.text == "You didn't spend anything in November.")
        #expect(a.list == nil)
    }

    @Test func spendTotalWithOnlyRefundsSaysWhatCameBack() async throws {
        // No purchases, so nothing was spent; not "You spent -$250.00 in November, across 0 purchases."
        let a = try await Self.inNovember("spendTotal", [Self.novemberRefund])
        #expect(a.text == "You didn't spend anything in November, and got $250.00 back in refunds.")
        #expect(a.list == nil)
        #expect(a.figures == [25_000])
    }

    @Test func spendTotalWhenRefundsTakeTheTotalBelowZeroSaysWhatCameBack() async throws {
        // $15 across two purchases and $250 back: not "You spent -$235.00 in November, across 2 purchases. Most went to …".
        let a = try await Self.inNovember("spendTotal", [Self.groceries10, Self.shopping5, Self.novemberRefund])
        #expect(a.text == "You got back $235.00 more than you spent in November: refunds were more than your 2 purchases.")
        #expect(a.list == nil)
        #expect(a.figures == [23_500])
    }

    @Test func twoBillsNamedTogetherAreRowsWithWhatTheyComeTo() async throws {
        let qs = try await QuestionReadingTests.questions()
        let kind = try #require(QuestionKind.named("recurringOne"))
        var r = Reading()
        r.streams = Array(qs.k.activeOut.prefix(2))
        #expect(r.streams.count == 2)
        let a = try #require(await qs.answer(kind, r))
        let list = try #require(a.list)
        let each = r.streams.map(qs.k.monthly), all = each.reduce(0, +)
        #expect(list.rows.map(\.label) == r.streams.map(\.merchant))
        #expect(list.rows.map(\.cents) == each.map { Optional($0) })
        #expect(list.after == "Together \(MoneyFormat.string(all)) a month, \(MoneyFormat.string(all * 12)) a year.")
        #expect(a.text == r.streams.map { "\($0.merchant) is about \(MoneyFormat.string(qs.k.monthly($0))) a month" }.joined(separator: ", ")
            + ": together \(MoneyFormat.string(all)) a month, \(MoneyFormat.string(all * 12)) a year.")
        // One bill is a sentence.
        r.streams = [r.streams[0]]
        #expect(await qs.answer(kind, r)?.list == nil)
    }

    @Test func threeThingsComparedAreRowsAndTwoAreASentence() async throws {
        let qs = try await QuestionReadingTests.questions()
        let kind = try #require(QuestionKind.named("spendCompare"))
        let top = qs.s.spendingByCategory(range: qs.k.thisYear).filter { $0.value > 0 }.sorted { $0.value > $1.value }.prefix(3)
        var r = Reading()
        r.things = top.map { .category($0.key) }
        let a = try #require(await qs.answer(kind, r))
        let list = try #require(a.list)
        #expect(list.rows.map(\.label) == r.things.map { qs.k.capitalized(qs.k.name($0)) })
        #expect(list.rows.count == 3)
        #expect(list.lead.hasPrefix("You spent "))
        r.things = Array(r.things.prefix(2))
        #expect(await qs.answer(kind, r)?.list == nil)
    }

    /// One recorded reading per kind that lists, with the rows it gives (figures from the test data).
    struct Pinned: Sendable, CustomTestStringConvertible {
        var kind: String, id: String, lead: String, rows: [AnswerRow], after: String
        var testDescription: String { kind }
    }

    static let pinned: [Pinned] = [
        Pinned(kind: "spendTotal", id: "n-spending-01", lead: "You spent $3,840.49 in August, across 65 purchases. Most went to:", rows: [
            AnswerRow(label: "Household", cents: 204873, detail: "53%"),
            AnswerRow(label: "Drinks & dining", cents: 62091, detail: "16%"),
            AnswerRow(label: "Groceries", cents: 56546, detail: "15%"),
        ], after: ""),
        Pinned(kind: "spendByCategory", id: "n-spending-19", lead: "You spent $3,809.57 in July. By category:", rows: [
            AnswerRow(label: "Household", cents: 203099, detail: "53%"),
            AnswerRow(label: "Groceries", cents: 70215, detail: "18%"),
            AnswerRow(label: "Drinks & dining", cents: 58648, detail: "15%"),
            AnswerRow(label: "Auto & transport", cents: 22090, detail: "6%"),
            AnswerRow(label: "Shopping", cents: 14471, detail: "4%"),
            AnswerRow(label: "Personal care & fitness", cents: 3900, detail: "1%"),
            AnswerRow(label: "Health", cents: 3387, detail: "1%"),
            AnswerRow(label: "Entertainment", cents: 2648, detail: "1%"),
            AnswerRow(label: "Other", cents: 2499, detail: "1%"),
        ], after: ""),
        Pinned(kind: "topStores", id: "n-spending-25", lead: "Where you spent the most this year:", rows: [
            AnswerRow(label: "Maple Court Apartments", cents: 2220000, detail: "12 purchases"),
            AnswerRow(label: "Fieldstone Foods", cents: 449365, detail: "55 purchases"),
            AnswerRow(label: "Greenleaf Market", cents: 354879, detail: "48 purchases"),
            AnswerRow(label: "DashDine", cents: 281172, detail: "90 purchases"),
            AnswerRow(label: "RideLoop", cents: 147777, detail: "76 purchases"),
        ], after: ""),
        Pinned(kind: "monthCompare", id: "n-spending-43", lead: "You spent $4,095.37 in November and $4,387.41 in September: $292.04 less. The biggest changes:", rows: [
            AnswerRow(label: "Shopping", cents: 33853, detail: "against $572.30 in September"),
            AnswerRow(label: "Drinks & dining", cents: 61386, detail: "against $638.14 in September"),
            AnswerRow(label: "Auto & transport", cents: 9309, detail: "against $108.77 in September"),
        ], after: ""),
        Pinned(kind: "monthRank", id: "n-spending-49", lead: "Of this year's full months, you spent the most in September and the least in February. Ranked, highest first:", rows: [
            AnswerRow(label: "September", cents: 438741),
            AnswerRow(label: "January", cents: 425095),
            AnswerRow(label: "November", cents: 409537),
            AnswerRow(label: "June", cents: 402030),
            AnswerRow(label: "August", cents: 384049),
            AnswerRow(label: "July", cents: 380957),
            AnswerRow(label: "March", cents: 372094),
            AnswerRow(label: "October", cents: 367267),
            AnswerRow(label: "May", cents: 356096),
            AnswerRow(label: "April", cents: 342704),
            AnswerRow(label: "February", cents: 327395),
        ], after: "December so far (10 days): $2,671.29, not ranked."),
        Pinned(kind: "bigPurchases", id: "n-spending-58", lead: "I found 12 purchases over $250.00 this year, $22,200.00 in all. The most recent:", rows: [
            AnswerRow(label: "Maple Court Apartments", cents: 185000, detail: "Dec 1"),
            AnswerRow(label: "Maple Court Apartments", cents: 185000, detail: "Nov 1"),
            AnswerRow(label: "Maple Court Apartments", cents: 185000, detail: "Oct 1"),
        ], after: ""),
        Pinned(kind: "incomeIn", id: "n-income-01", lead: "$6,258.54 came in in September:", rows: [
            AnswerRow(label: "Salary", cents: 625080),
            AnswerRow(label: "Interest", cents: 774),
        ], after: ""),
        Pinned(kind: "incomeAverage", id: "n-income-07", lead: "Your income averaged $6,258.37 a month over the last 6 full months (June to November), from $6,257.37 in June to $6,259.42 in November. That includes interest:", rows: [
            AnswerRow(label: "Salary", cents: 625080, detail: "a month"),
            AnswerRow(label: "Interest", cents: 757, detail: "a month"),
        ], after: ""),
        Pinned(kind: "balance", id: "n-accounts-03", lead: "Your balances:", rows: [
            AnswerRow(label: "Checking and savings", cents: 4373230),
            AnswerRow(label: "Everyday Checking", cents: 1414896),
        ], after: "Together $57,881.26."),
        Pinned(kind: "allBalances", id: "n-accounts-06", lead: "Your accounts:", rows: [
            AnswerRow(label: "Everyday Checking", cents: 1414896),
            AnswerRow(label: "Rainy Day Savings", cents: 2958334),
            AnswerRow(label: "Northpoint IRA", cents: 1547814),
            AnswerRow(label: "Summit 401(k)", cents: 5100837),
            AnswerRow(label: "Granite Card", cents: 89285, minus: true),
            AnswerRow(label: "Harbor Rewards", cents: 190495, minus: true),
        ], after: "In all: $43,732.30 in checking and savings, $66,486.51 in investments and $2,797.80 owed on cards. Net worth: $107,421.01."),
        Pinned(kind: "cardDebt", id: "n-accounts-11", lead: "You owe $2,797.80 across your cards:", rows: [
            AnswerRow(label: "Granite Card", cents: 89285),
            AnswerRow(label: "Harbor Rewards", cents: 190495),
        ], after: ""),
        Pinned(kind: "netWorth", id: "n-netWorth-02", lead: "Your net worth is $107,421.01:", rows: [
            AnswerRow(label: "Checking", cents: 1414896),
            AnswerRow(label: "Savings", cents: 2958334),
            AnswerRow(label: "Investments", cents: 6648651),
            AnswerRow(label: "Owed on cards", cents: 279780, minus: true),
        ], after: ""),
        Pinned(kind: "budgetOver", id: "n-budget-14", lead: "In November you spent $4,095.37 against a $3,550.00 plan. Over budget in November:", rows: [
            AnswerRow(label: "Drinks & dining", cents: 61386, detail: "spent of $475.00"),
            AnswerRow(label: "Groceries", cents: 91968, detail: "spent of $575.00"),
            AnswerRow(label: "Shopping", cents: 33853, detail: "spent of $200.00"),
        ], after: ""),
        Pinned(kind: "budgetPastMonth", id: "n-budget-25", lead: "In October you spent $3,672.67 against a $3,350.00 plan: $322.67 over. Over budget:", rows: [
            AnswerRow(label: "Household", cents: 202726, detail: "spent of $1,900.00"),
            AnswerRow(label: "Drinks & dining", cents: 54135, detail: "spent of $475.00"),
            AnswerRow(label: "Groceries", cents: 65261, detail: "spent of $550.00"),
            AnswerRow(label: "Shopping", cents: 24040, detail: "spent of $200.00"),
            AnswerRow(label: "Auto & transport", cents: 10299, detail: "spent of $100.00"),
            AnswerRow(label: "Health", cents: 1759, detail: "spent of $0.00"),
        ], after: ""),
        Pinned(kind: "subscriptions", id: "n-bills-01", lead: "You have 5 subscriptions, $90.47 a month ($1,085.64 a year):", rows: [
            AnswerRow(label: "AI Assist Pro", cents: 2000, detail: "next Dec 17"),
            AnswerRow(label: "CloudNote", cents: 499, detail: "next Jan 9"),
            AnswerRow(label: "Pulse Fitness", cents: 3900, detail: "next Jan 3"),
            AnswerRow(label: "Streamflix", cents: 1549, detail: "next Jan 5"),
            AnswerRow(label: "TuneBox", cents: 1099, detail: "next Dec 22"),
        ], after: ""),
        Pinned(kind: "billsTotal", id: "n-bills-19", lead: "Your bills come to $2,039.43 a month, and subscriptions $90.47:", rows: [
            AnswerRow(label: "Maple Court Apartments", cents: 185000, detail: "Bill"),
            AnswerRow(label: "Lakeview Electric", cents: 7943, detail: "Bill"),
            AnswerRow(label: "Skyline Fiber", cents: 6500, detail: "Bill"),
            AnswerRow(label: "Tempo Mobile", cents: 4500, detail: "Bill"),
            AnswerRow(label: "Pulse Fitness", cents: 3900, detail: "Subscription"),
            AnswerRow(label: "AI Assist Pro", cents: 2000, detail: "Subscription"),
            AnswerRow(label: "Streamflix", cents: 1549, detail: "Subscription"),
            AnswerRow(label: "TuneBox", cents: 1099, detail: "Subscription"),
            AnswerRow(label: "CloudNote", cents: 499, detail: "Subscription"),
        ], after: "$2,129.90 a month in all."),
        Pinned(kind: "upcoming", id: "n-bills-25", lead: "$140.99 is due in the next 14 days (through Dec 23):", rows: [
            AnswerRow(label: "Skyline Fiber", cents: 6500, detail: "Due Dec 12"),
            AnswerRow(label: "AI Assist Pro", cents: 2000, detail: "Due Dec 17"),
            AnswerRow(label: "Tempo Mobile", cents: 4500, detail: "Due Dec 20"),
            AnswerRow(label: "TuneBox", cents: 1099, detail: "Due Dec 22"),
        ], after: ""),
        Pinned(kind: "cardPayment", id: "n-bills-35", lead: "Your upcoming credit card payments:", rows: [
            AnswerRow(label: "Granite Card payment", cents: 70433, detail: "Due Dec 25"),
            AnswerRow(label: "Harbor Rewards payment", cents: 135130, detail: "Due Dec 25"),
        ], after: "Together $2,055.63."),
        Pinned(kind: "recurringCompare", id: "recurringCompare:0,1", lead: "Side by side:", rows: [
            AnswerRow(label: "Skyline Fiber", cents: 6500, detail: "next due Dec 12"),
            AnswerRow(label: "Tempo Mobile", cents: 4500, detail: "next due Dec 20"),
        ], after: "Skyline Fiber is the bigger one, by $20.00."),
    ]

    @Test(arguments: pinned) func eachKindGivesItsRowsAndKeepsItsSentence(_ p: Pinned) async throws {
        let qs = try await QuestionReadingTests.questions()
        let found = try #require(await Self.answers(qs).first { $0.id == p.id }, "no recorded reading \(p.id)")
        #expect(found.kind.id == p.kind)
        let list = try #require(found.answer.list)
        #expect(list.lead == p.lead)
        #expect(list.rows.map(\.label) == p.rows.map(\.label))
        #expect(list.rows.map(\.cents) == p.rows.map(\.cents))
        #expect(list.rows.map(\.detail) == p.rows.map(\.detail))
        #expect(list.rows.map(\.minus) == p.rows.map(\.minus))
        #expect(list.after == p.after)
        // The sentence is the one recorded before lists existed.
        #expect(found.answer.text == found.golden, "\(p.id) text")
    }

    /// Questions over the test world with its ledger changed (a card left out, a bill ended).
    static func questions(editing edit: (inout Ledger) -> Void) async throws -> Questions {
        let ins = try await AskWorld.insights()
        var ledger = ins.ledger
        edit(&ledger)
        return Questions(data: AskData(insights: Insights(ledger: ledger, netWorthDays: ins.netWorthDays, today: ins.today)))
    }

    @Test func oneThingIsNotAList() async throws {
        // One card.
        let one = try await Self.questions { l in
            if let second = l.accounts.lastIndex(where: { $0.kind == .credit }), l.accounts.filter({ $0.kind == .credit }).count > 1 {
                l.accounts[second].includeInNetWorth = false
            }
        }
        #expect(one.k.lines([.cards]).count == 1)
        let cardDebt = try #require(QuestionKind.named("cardDebt"))
        #expect(await one.answer(cardDebt, Reading())?.list == nil)
        #expect(await one.answer(cardDebt, Reading()) != nil)
        // One subscription.
        let keep = try #require(one.k.activeOut.first { $0.isSubscription && !one.k.longCycle($0) }).id
        let oneSub = try await Self.questions { l in
            for i in l.recurring.indices where l.recurring[i].isSubscription && l.recurring[i].id != keep { l.recurring[i].isActive = false }
        }
        #expect(oneSub.k.activeOut.filter(\.isSubscription).count == 1)
        let subs = try #require(QuestionKind.named("subscriptions"))
        #expect(await oneSub.answer(subs, Reading())?.list == nil)
        // One account.
        let qs = try await QuestionReadingTests.questions()
        let balance = try #require(QuestionKind.named("balance"))
        var r = Reading()
        r.accounts = [AccountPick(label: "Checking", cents: qs.k.checking, kind: "checking")]
        #expect(await qs.answer(balance, r)?.list == nil)
        // One place.
        let top = try #require(QuestionKind.named("topStores"))
        r = Reading()
        r.count = 1
        let a = try #require(await qs.answer(top, r))
        #expect(a.list == nil)
        // One kind of income.
        let salaryOnly = try await Self.questions { l in l.transactions.removeAll { $0.effectiveCategoryID == .interest } }
        let income = try #require(QuestionKind.named("incomeIn"))
        #expect(await salaryOnly.answer(income, Reading())?.list == nil)
    }

    @Test func whatsOwedIsMinusOnlyWhenItTakesAway() async throws {
        let qs = try await QuestionReadingTests.questions()
        #expect(qs.owedRow("Owed on cards", 27_978) == AnswerRow(label: "Owed on cards", cents: 27_978, minus: true))
        // A card in credit is a plain row with the positive amount.
        #expect(qs.owedRow("Granite Card", -500) == AnswerRow(label: "Granite Card", cents: 500, minus: false))
        #expect(qs.owedRow("Granite Card", 0).minus == false)
    }

    @Test func aListAnswerWithPlacesFollowsTheRowsWithThem() async throws {
        let ins = try await AskWorld.insights()
        let two = PlaceListAnswerTests.twoPlaces(ins)
        let qs = try await PlaceListAnswerTests.questions(counting: Set(two.map(\.key)), reviewed: false)
        let kind = try #require(QuestionKind.named("spendCompare"))
        let cats = qs.s.spendingByCategory(range: PlaceListAnswerTests.november).filter { $0.value > 0 }.sorted { $0.value > $1.value }.prefix(2)
        var r = Reading()
        r.things = [PlaceListAnswerTests.coffee] + cats.map { .category($0.key) }
        r.period = Period(range: PlaceListAnswerTests.november, words: "in November")
        let a = try #require(await qs.answer(kind, r))
        let list = try #require(a.list)
        #expect(list.rows.count == 3)
        #expect(list.after.contains("Places counted for coffee:"))
        #expect(list.after.contains("Check places to change them."))
        #expect(a.text.hasSuffix(list.after.components(separatedBy: " Places counted").last.map { " Places counted" + $0 } ?? "?"))
        for p in two { #expect(list.after.contains(p.name)) }
        #expect(Self.amounts(list).sorted() == AnswerCheck.amounts(in: a.text).sorted())
    }
}

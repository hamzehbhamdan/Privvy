import Testing
import Foundation
@testable import MoneyCore

@Suite struct QuestionChartsTests {
    static func questions() async throws -> Questions {
        Questions(data: AskData(insights: try await AskWorld.insights()))
    }

    static func answer(_ id: String, _ qs: Questions, _ edit: (inout Reading) -> Void) async throws -> QuestionAnswer {
        let kind = try #require(QuestionKind.named(id))
        var r = Reading()
        edit(&r)
        return try #require(await qs.answer(kind, r), "no answer for \(id)")
    }

    static func month(_ m: MonthKey) -> Period {
        Period(range: DayRange(m.firstDay, min(m.lastDay, AskWorld.today)), words: "in \(m.title)")
    }

    @Test func chartsAddUpToTheAnswer() async throws {
        let qs = try await Self.questions()
        let ins = try await AskWorld.insights()
        let today = AskWorld.today

        // Where the money went last month: the bars add up to the total.
        let last = today.monthKey.previous
        let byCat = try await Self.answer("spendByCategory", qs) { $0.period = Self.month(last) }
        let cat = try #require(byCat.chart)
        #expect(cat.style == .ranked)
        #expect(!cat.points.isEmpty)
        #expect(cat.points.map(\.cents) == cat.points.map(\.cents).sorted(by: >))
        #expect(cat.points.reduce(Cents(0)) { $0 + $1.cents } == byCat.figures[0])

        // Groceries in November: November's bar is the answer's figure, and it is the last bar.
        let groceries = try #require(ins.ledger.categories.first { $0.name == "Groceries" }).id
        let nov = MonthKey(year: today.year, month: 11)
        let on = try await Self.answer("spendOn", qs) { $0.things = [.category(groceries)]; $0.period = Self.month(nov) }
        let bars = try #require(on.chart)
        #expect(bars.style == .bars)
        #expect(bars.points.last?.cents == on.figures[0])
        #expect(bars.points.last?.label == "Nov")
        #expect(bars.points.count <= 6)

        // Net worth over a year: a line, one point a day, ending at today's net worth.
        let nw = try await Self.answer("netWorthChange", qs) { $0.span = .oneYear; $0.spans = [.oneYear] }
        let line = try #require(nw.chart)
        #expect(line.style == .line)
        #expect(line.points.last?.cents == ins.netWorthCents)
        #expect(line.points.last?.day == today)
        // Past 120 days the line keeps a point a week, like the chat chart.
        let all = try await Self.answer("netWorthChange", qs) { $0.span = .all; $0.spans = [.all] }
        let allDays = ins.netWorthDays.filter { $0.day <= today }.count
        let allChart = try #require(all.chart)
        #expect(allChart.points.count <= allDays / 7 + 2)
        #expect(allChart.points.last?.cents == ins.netWorthCents)
        // The high and low answer's default span is a year, and so is its chart.
        let high = try await Self.answer("netWorthHigh", qs) { _ in }
        #expect(high.chart?.points.first?.day == line.points.first?.day)

        // A balance reads fine without one.
        let acct = AccountPick(label: "Checking", cents: 100, kind: "checking")
        let bal = try await Self.answer("balance", qs) { $0.accounts = [acct] }
        #expect(bal.chart == nil)
    }

    @Test func averageBarsAreTheAveragedMonthsAndAverageToTheFigure() async throws {
        let qs = try await Self.questions()
        for n in [3, 6, 12] {
            let a = try await Self.answer("spendAverage", qs) { $0.overMonths = n }
            let chart = try #require(a.chart)
            let months = qs.k.averagedMonths(n)
            #expect(chart.points.count == months.count)
            #expect(chart.points.compactMap(\.day) == months.map(\.firstDay))
            #expect(chart.points.reduce(Cents(0)) { $0 + $1.cents } / Cents(months.count) == a.figures[0])
        }
    }

    @Test func barsNeverStartBeforeTheData() async throws {
        let qs = try await Self.questions()
        let first = try #require(qs.dataStart).monthKey
        let today = AskWorld.today.monthKey
        let spend = try await Self.answer("spendTotal", qs) { $0.period = qs.thisMonth }
        let chart = try #require(spend.chart)
        #expect(chart.points.last?.day == today.firstDay)
        #expect(chart.points.allSatisfy { ($0.day ?? today.firstDay) >= first.firstDay })
        #expect(chart.points.count == min(6, ((today.year - first.year) * 12 + today.month - first.month) + 1))
        // The last bar is the month so far, which is the answer's figure.
        #expect(chart.points.last?.cents == spend.figures[0])
        #expect(chart.note?.contains("only to today") == true)
    }

    @Test func barsStopAtTheFirstMonthWithData() async throws {
        let qs = try await Self.questions()
        let first = try #require(qs.dataStart).monthKey
        // Three months after the data starts: only the months since, not six.
        let end = first.adding(months: 2)
        let a = try await Self.answer("spendTotal", qs) { $0.period = Self.month(end) }
        let chart = try #require(a.chart)
        #expect(chart.points.compactMap(\.day) == [first, first.next, end].map(\.firstDay))
        // The month the data starts in alone has nothing to compare, so no chart.
        let one = try await Self.answer("spendTotal", qs) { $0.period = Self.month(first) }
        #expect(one.chart == nil)
    }

    @Test func averageOfTwoThingsChartsTheFirstOnly() async throws {
        let qs = try await Self.questions()
        let ins = try await AskWorld.insights()
        let g = try #require(ins.ledger.categories.first { $0.name == "Groceries" }).id
        let h = try #require(ins.ledger.categories.first { $0.name == "Household" }).id
        for things in [[Thing.category(g)], [.category(g), .category(h)]] {
            let a = try await Self.answer("spendAverage", qs) { $0.things = things; $0.overMonths = 6 }
            let chart = try #require(a.chart)
            #expect(chart.points.reduce(Cents(0)) { $0 + $1.cents } / Cents(chart.points.count) == a.figures[0])
            #expect(chart.title == "Spending each month: Groceries")
        }
    }

    @Test func comparedMonthBeforeTheDataLeavesNoZeroBar() async throws {
        let qs = try await Self.questions()
        let first = try #require(qs.dataStart).monthKey
        let before = first.adding(months: -2), later = first.adding(months: 1)
        let c = try await Self.answer("monthCompare", qs) { $0.months = [later, before] }
        // One month left with data: no chart.
        #expect(c.chart == nil)
        // A far-apart pair with both in the data still shows just the two.
        let far = try await Self.answer("monthCompare", qs) { $0.months = [first, AskWorld.today.monthKey.previous] }
        #expect(far.chart?.points.count == 2)
    }

    @Test func comparedMonthsComeLast() async throws {
        let qs = try await Self.questions()
        let today = AskWorld.today.monthKey
        let a = today.previous, b = a.previous
        let c = try await Self.answer("monthCompare", qs) { $0.months = [a, b] }
        let chart = try #require(c.chart)
        #expect(chart.points.suffix(2).compactMap(\.day) == [b.firstDay, a.firstDay])
        #expect(chart.points.suffix(2).map(\.cents) == [c.figures[1], c.figures[0]])
    }

    @Test func cashFlowBarsAreWhatWasLeft() async throws {
        let qs = try await Self.questions()
        let a = try await Self.answer("cashFlow", qs) { _ in }
        let chart = try #require(a.chart)
        #expect(chart.style == .bars)
        let months = chart.points.compactMap(\.day).map(\.monthKey)
        #expect(months.last == AskWorld.today.monthKey)
        let net = months.map { qs.s.cashFlow(range: qs.k.monthRange($0)).net }
        #expect(chart.points.map(\.cents) == net)
        let two = try await Self.answer("cashFlow", qs) { $0.overMonths = 3 }
        #expect(two.chart?.points.count == 3)
    }

    @Test func aListChartsWithItsOwnSpending() async throws {
        let ins = try await AskWorld.insights()
        let two = PlaceListAnswerTests.twoPlaces(ins)
        let qs = try await PlaceListAnswerTests.questions(counting: Set(two.map(\.key)), reviewed: true)
        let a = try await Self.answer("spendOn", qs) {
            $0.things = [PlaceListAnswerTests.coffee]
            $0.period = Period(range: PlaceListAnswerTests.november, words: "in November")
        }
        #expect(a.chart?.points.last?.cents == a.figures[0])
    }

    // MARK: Things that share a purchase

    @Test func noChartAddsUpThingsThatShareAPurchase() async throws {
        let qs = Questions(data: AskData(insights: try await AskWorld.mixed()))
        let dining = Thing.category("dining"), juniper = Thing.store("Juniper Kitchen")
        let months = [MonthKey(year: 2026, month: 11), MonthKey(year: 2026, month: 10)]
        // Juniper Kitchen's purchases are in Drinks & dining already: the answer leaves the total out, and so does the chart.
        let compare = try await Self.answer("monthCompare", qs) { $0.things = [dining, juniper]; $0.months = months }
        #expect(compare.text.contains("One is part of the other"), "\(compare.text)")
        #expect(compare.chart == nil)
        let side = try await Self.answer("spendCompare", qs) { $0.things = [dining, juniper]; $0.period = Self.month(months[0]) }
        // spendCompare has no chart today, so this check only guards a chart that's added later.
        #expect(side.chart == nil)
    }

    /// The overlap is only in a charted month outside the two compared: Juniper Kitchen's November and December
    /// purchases are moved to Shopping, so it shares a purchase with Drinks & dining only in October. Comparing
    /// December with November, the answer adds them up (the compared months share nothing), but the chart also
    /// shows October, where they overlap: no chart.
    @Test func noChartWhenThingsShareAPurchaseOnlyInAnotherChartedMonth() async throws {
        let ins = try await AskWorld.mixed()
        var ledger = ins.ledger
        let key = MerchantMatch.key("Juniper Kitchen")
        let november = MonthKey(year: 2026, month: 11).firstDay
        for i in ledger.transactions.indices where ledger.transactions[i].day >= november
            && ledger.transactions[i].amountCents > 0
            && MerchantMatch.key(ledger.transactions[i].merchantName ?? ledger.transactions[i].name) == key {
            ledger.transactions[i].userCategoryID = "shopping"
            ledger.transactions[i].categoryID = "shopping"
        }
        let qs = Questions(data: AskData(insights: Insights(ledger: ledger, netWorthDays: ins.netWorthDays, today: ins.today)))
        let dining = Thing.category("dining"), juniper = Thing.store("Juniper Kitchen")
        let dec = MonthKey(year: 2026, month: 12), nov = MonthKey(year: 2026, month: 11), oct = MonthKey(year: 2026, month: 10)
        // The setup: no shared purchase in the two compared months, one in October.
        #expect(qs.overlap([dining, juniper], in: [qs.k.monthRange(dec), qs.k.monthRange(nov)]) == .none)
        try #require(qs.overlap([dining, juniper], in: [qs.k.monthRange(oct)]) != .none)
        let a = try await Self.answer("monthCompare", qs) { $0.things = [dining, juniper]; $0.months = [dec, nov] }
        #expect(!a.text.contains("aren't added together"), "\(a.text)")
        #expect(a.chart == nil)
    }

    @Test func thingsThatShareNoPurchaseKeepTheirChart() async throws {
        let qs = Questions(data: AskData(insights: try await AskWorld.mixed()))
        let things: [Thing] = [.category("dining"), .category("shopping")]
        let months = [MonthKey(year: 2026, month: 11), MonthKey(year: 2026, month: 10)]
        let a = try await Self.answer("monthCompare", qs) { $0.things = things; $0.months = months }
        let chart = try #require(a.chart)
        for p in chart.points {
            let range = qs.k.monthRange(try #require(p.day).monthKey)
            #expect(p.cents == things.reduce(Cents(0)) { $0 + qs.spent($1, range).cents })
        }
        #expect(chart.points.last?.cents == a.figures[0])
    }
}

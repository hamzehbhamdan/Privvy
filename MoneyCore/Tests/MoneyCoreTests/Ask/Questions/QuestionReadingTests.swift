import Testing
import Foundation
@testable import MoneyCore

@Suite struct QuestionReadingTests {
    static func questions() async throws -> Questions {
        Questions(data: AskData(insights: try await AskWorld.insights()))
    }

    /// Apple's fill, as the golden recorded it: the golden's own `thing=`, `account=` or `stream=` value.
    static func fill(for g: GoldenTyped) -> @Sendable (String, [String]) async -> String? {
        let filled = g.details.filter { $0.hasPrefix("thing=") || $0.hasPrefix("account=") || $0.hasPrefix("stream=") }
        return { about, _ in
            let key = about.contains("spending category") ? "thing=" : about.contains("accounts") ? "account=" : "stream="
            return filled.first { $0.hasPrefix(key) }.map { String($0.dropFirst(key.count)) }
        }
    }

    @Test func readsEveryGoldenAsThePrototypeDid() async throws {
        let qs = try await Self.questions()
        var checked = 0
        for g in Golden.typed {
            guard let kind = QuestionKind.named(g.type) else { continue }
            if g.details.contains("unknowable") || g.details.contains("past") { continue }
            let r = await qs.read(g.normalized, for: kind, fill: Self.fill(for: g))
            var want = Self.readSinceRound3[g.id]
                ?? g.details.filter { !$0.hasPrefix("missing:") && !["unknowable", "past", "beforeData"].contains($0) }
            var got = qs.describe(r)
            // The reading holds spendByCategory's default period; the prototype's answer chose it later.
            if kind.id == "spendByCategory", !want.contains(where: { $0.hasPrefix("period=") }) {
                #expect(got.contains { $0.hasPrefix("period=") }, "\(g.id) has a default period")
                got.removeAll { $0.hasPrefix("period=") }
                want.removeAll { $0.hasPrefix("period=") }
            }
            #expect(got == want, "\(g.id): \(g.normalized)")
            checked += 1
        }
        #expect(checked >= 213, "checked \(checked)")
    }

    /// Goldens read better since round 3: a bare amount after "over" or "bigger than" is read (`QuestionWords.amount`);
    /// since Dec 17, "since last december" is a year of net worth, and two places compared as a habit ("do I spend
    /// more on…") are compared over this year.
    static let readSinceRound3: [String: [String]] = [
        "n-spending-56": ["period=this month", "amount=$75.00"],
        "n-spending-60": ["period=in October", "amount=$500.00"],
        "n-outside-19": ["amount=$200.00"],
        "n-netWorth-07": ["span=oneYear"],
        "n-bills-17": ["period=this year", "things=Streamflix"],
    ]

    @Test func wordsTheAnswersReadAreInTheReading() async throws {
        let qs = try await Self.questions()
        func read(_ words: String, _ id: String) async -> Reading {
            await qs.read(words, for: QuestionKind.named(id)!, fill: nil)
        }
        #expect(await read("what's my average monthly income over the last 4 months", "incomeAverage").overMonths == 4)
        #expect(await read("what do I spend on dining in a typical month", "spendAverage").overMonths == 6)
        #expect(await read("average spending this year", "spendAverage").overMonths == 11)
        #expect(await read("how much did I have left each month over the last 3 months", "cashFlow").overMonths == 3)
        #expect(await read("how has my net worth changed over the last month and the last three months", "netWorthChange").spans
                == [.oneMonth, .threeMonths])
        #expect(await read("what would be left in checking and savings together after paying rent", "payFrom").together)
        #expect(await read("how much freelance income came in last month", "incomeIn").notes
                == ["I can't tell which of it is freelance income; here's everything that came in."])
        #expect(await read("where did my money go each month", "spendByCategory").period?.words == "this month")
    }

    // MARK: Guard C: reading

    /// "Since" a holiday starts on the last one that has passed (today is Thursday Dec 10, 2026) and runs to today.
    @Test func sinceAHolidayStartsOnTheLastOneThatPassed() async throws {
        let qs = try await Self.questions()
        let t = AskWorld.today
        func period(_ words: String) async -> DayRange? {
            await qs.read(words, for: QuestionKind.named("spendTotal")!, fill: nil).period?.range
        }
        #expect(await period("what have i spent since christmas") == DayRange(DayKey(2025, 12, 25), t))
        #expect(await period("my total outgoings since halloween") == DayRange(DayKey(2026, 10, 31), t))
        #expect(await period("how much went out since thanksgiving") == DayRange(DayKey(2026, 11, 26), t))
        #expect(await period("spending since new year's") == DayRange(DayKey(2026, 1, 1), t))
        // Not "since": the holiday still names its December, as before.
        #expect(await period("what did i spend at christmas") == DayRange(DayKey(2026, 12, 1), t))
        let r = await qs.read("groceries since thanksgiving", for: QuestionKind.named("spendOn")!, fill: nil)
        #expect(r.period?.range == DayRange(DayKey(2026, 11, 26), t))
    }

    /// A holiday that falls today has passed: the period is that day only.
    @Test func aHolidayFallingTodayIsAPeriodOfThatDay() async throws {
        let base = try await AskWorld.insights()
        let day = DayKey(2026, 12, 25)
        let qs = Questions(data: AskData(insights: Insights(ledger: base.ledger, netWorthDays: base.netWorthDays, today: day)))
        let r = await qs.read("what did i spend since christmas", for: QuestionKind.named("spendTotal")!, fill: nil)
        #expect(r.period?.range == DayRange(day, day))
    }

    @Test func yearlyIsReadFromBillQuestions() async throws {
        let qs = try await Self.questions()
        func yearly(_ id: String, _ words: String) async -> Bool {
            await qs.read(words, for: QuestionKind.named(id)!, fill: nil).yearly
        }
        #expect(await yearly("recurringOne", "what does streamflix cost me over the year"))
        #expect(await yearly("recurringOne", "streamflix, how much per year"))
        #expect(await yearly("billsTotal", "what do all my bills come to annually"))
        #expect(await yearly("subscriptions", "my yearly subscription cost"))
        #expect(await yearly("billsTotal", "bills in a year"))
        #expect(!(await yearly("billsTotal", "how much are my bills each month")))
        #expect(!(await yearly("recurringOne", "what did streamflix cost a year ago")))
        #expect(!(await yearly("spendTotal", "what did i spend per year")))
    }

    @Test func yearlyChangesTheFiguresNotTheType() async throws {
        let qs = try await Self.questions()
        let monthly = try await AnswerFeaturesTests.ask(qs, "billsTotal", "what do my bills add up to")
        let yearly = try await AnswerFeaturesTests.ask(qs, "billsTotal", "what do my bills add up to annually")
        #expect(!monthly.reading.yearly && yearly.reading.yearly)
        #expect(!monthly.answer.text.contains("a year in all"), "\(monthly.answer.text)")
        #expect(yearly.answer.text.contains("a year in all"), "\(yearly.answer.text)")
        // The year's figure is the monthly total times twelve (every bill here is paid monthly), and is a shown figure.
        let all = try #require(monthly.answer.figures.dropFirst(2).first)
        #expect(yearly.answer.text.contains(MoneyFormat.string(all * 12)), "\(yearly.answer.text)")
        #expect(yearly.answer.figures.contains(all * 12))
        let one = try await AnswerFeaturesTests.ask(qs, "recurringOne", "what does streamflix cost over the year")
        let monthlyFig = try #require(qs.k.streamsNamed("streamflix").first.map(qs.k.monthly))
        // A bill's answer always says its year, so the flag leaves it as it is.
        #expect(one.reading.yearly && one.answer.text.contains("\(MoneyFormat.string(monthlyFig * 12)) a year"), "\(one.answer.text)")
        #expect(one.answer.figures.contains(monthlyFig * 12))
        let two = try await AnswerFeaturesTests.ask(qs, "recurringCompare", "streamflix against my gym membership, what is each per year")
        #expect(two.reading.yearly && two.answer.text.contains("A year: Streamflix"), "\(two.answer.text)")
    }

    @Test func aRowPerMonthIsANamedDetailOnlyTheTypesThatGiveOneAnswer() async throws {
        let qs = try await Self.questions()
        func named(_ words: String) async -> NamedDetails { await qs.named(words) }
        let a = await named("how much on groceries each month over the last 6 months")
        #expect(a.perMonth)
        #expect(await named("dining month by month this year").perMonth)
        #expect(await named("restaurants every month since june").perMonth)
        // No store or category, or no span: nothing extra is named.
        #expect(!(await named("how much did i spend each month over the last 6 months")).perMonth)
        #expect(!(await named("what did i spend on groceries per month")).perMonth)
        #expect(!(await named("what did i spend on groceries last month")).perMonth)
        // Near miss: a bill named is its own monthly figure, so the bill types still answer it.
        let bill = await named("what do i pay streamflix each month over the last 6 months")
        #expect(bill.bills && !bill.perMonth)
        let billKind = try #require(QuestionKind.named("recurringOne"))
        var billReading = Reading()
        billReading.streams = qs.k.streamsNamed("streamflix")
        #expect(!bill.ignored(by: billKind, reading: billReading))
        let average = try #require(QuestionKind.named("spendAverage"))
        let r = Reading()
        var d = NamedDetails()
        d.perMonth = true
        #expect(d.ignored(by: try #require(QuestionKind.named("spendTotal")), reading: r))
        #expect(!d.ignored(by: average, reading: r))
        #expect(!d.ignored(by: try #require(QuestionKind.named("monthRank")), reading: r))
        #expect(!d.ignored(by: try #require(QuestionKind.named("cashFlow")), reading: r))
    }
}

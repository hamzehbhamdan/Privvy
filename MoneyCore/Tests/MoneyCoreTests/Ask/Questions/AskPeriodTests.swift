import Testing
import Foundation
@testable import MoneyCore

/// How Ask reads time periods: spans of months ("the last 3 months", "12mo"), month ranges ("Aug–Oct"), months to
/// average, each month since a month, bills in a month ahead, and vague recent words ("lately").
/// Today in the test world is Dec 10, 2026.
@Suite struct AskPeriodTests {
    static let today = AskWorld.today
    static func d(_ y: Int, _ m: Int, _ day: Int) -> DayKey { DayKey(y, m, day) }

    static func read(_ words: String, _ id: String) async throws -> Reading {
        let qs = try await QuestionReadingTests.questions()
        return await qs.read(words, for: try #require(QuestionKind.named(id)), fill: nil)
    }

    static func ask(_ id: String, _ words: String) async throws -> (reading: Reading, answer: QuestionAnswer) {
        try await AnswerFeaturesTests.ask(try await QuestionReadingTests.questions(), id, words)
    }

    // MARK: Spans of months

    /// "The last 3 months" is three calendar months, this one included: the months the cash-flow lists count, said
    /// with the day they start.
    @Test func lastNMonthsAreCalendarMonthsWithThisOne() async throws {
        let r = try await Self.read("how much did I spend over the last 3 months", "spendTotal")
        #expect(r.period?.range == DayRange(Self.d(2026, 10, 1), Self.today))
        #expect(r.period?.words == "over the last 3 months (since Oct 1)")
        let two = try await Self.read("what went on groceries in the past two months", "spendOn")
        #expect(two.period?.range == DayRange(Self.d(2026, 11, 1), Self.today))
    }

    @Test func monthAbbreviationsAreMonths() async throws {
        let cases: [(String, String, DayKey)] = [
            ("groceries total 12mo", "spendOn", Self.d(2026, 1, 1)),
            ("spending last 3 mos", "spendTotal", Self.d(2026, 10, 1)),
            ("total spent past 6mths", "spendTotal", Self.d(2026, 7, 1)),
        ]
        for (words, id, start) in cases {
            let r = try await Self.read(words, id)
            #expect(r.period?.range == DayRange(start, Self.today), "\(words)")
        }
    }

    @Test func fullMonthsLeaveThisMonthOut() async throws {
        let r = try await Self.read("what did I spend over the last 3 full months", "spendTotal")
        #expect(r.period?.range == DayRange(Self.d(2026, 9, 1), Self.d(2026, 11, 30)))
        #expect(r.period?.words == "over the last 3 full months (September to November)")
    }

    @Test func monthsAgoIsNotASpan() async throws {
        let r = try await Self.read("what did I spend on groceries 6 months ago", "spendOn")
        #expect(r.period?.range == DayRange(Self.d(2026, 6, 1), Self.d(2026, 6, 30)))
    }

    @Test func pastMonthAndLastMonthKeepTheirMeaning() async throws {
        #expect(try await Self.read("what did I spend in the past month", "spendTotal").period?.range == DayRange(Self.d(2026, 11, 11), Self.today))
        #expect(try await Self.read("what did I spend last month", "spendTotal").period?.range == DayRange(Self.d(2026, 11, 1), Self.d(2026, 11, 30)))
    }

    // MARK: Month ranges

    @Test func monthRangesAreTheirMonths() async throws {
        let cases: [(String, DayRange, String)] = [
            ("total spending Aug-Oct", DayRange(Self.d(2026, 8, 1), Self.d(2026, 10, 31)), "from August to October"),
            ("what did I spend from march through may", DayRange(Self.d(2026, 3, 1), Self.d(2026, 5, 31)), "from March to May"),
            ("spending between June and September", DayRange(Self.d(2026, 6, 1), Self.d(2026, 9, 30)), "from June to September"),
            ("spending Feb\u{2013}Apr 2026", DayRange(Self.d(2026, 2, 1), Self.d(2026, 4, 30)), "from February to April"),
            ("what did I spend Nov to Feb", DayRange(Self.d(2025, 11, 1), Self.d(2026, 2, 28)), "from November 2025 to February"),
            ("spending from October to December", DayRange(Self.d(2026, 10, 1), Self.today), "from October to December"),
        ]
        for (words, range, said) in cases {
            let r = try await Self.read(words, "spendTotal")
            #expect(r.period?.range == range, "\(words)")
            #expect(r.period?.words == said, "\(words)")
        }
    }

    /// A month named alone is not a range.
    @Test func oneMonthIsNotARange() async throws {
        #expect(try await Self.read("what did I spend in may", "spendTotal").period?.range == DayRange(Self.d(2026, 5, 1), Self.d(2026, 5, 31)))
    }

    // MARK: Averages over months named

    @Test func averagesOverARangeEndingLastMonth() async throws {
        let (r, a) = try await Self.ask("spendAverage", "avg monthly spend from feb through nov")
        #expect(r.overMonths == 10)
        #expect(a.text.contains("(February to November)"), "\(a.text)")
        #expect(try await Self.read("average income Aug-Nov", "incomeAverage").overMonths == 4)
        // December isn't over: the months up to it.
        #expect(try await Self.read("average monthly spending Sep-Dec", "spendAverage").overMonths == 3)
    }

    @Test func averagesSinceAMonth() async throws {
        #expect(try await Self.read("what have I spent a month on average since august", "spendAverage").overMonths == 4)
    }

    // MARK: Cash flow month by month

    @Test func cashFlowPerMonthOverARange() async throws {
        let (_, a) = try await Self.ask("cashFlow", "how much was left over per month Aug-Oct")
        for m in ["August 2026", "September 2026", "October 2026"] { #expect(a.text.contains(m), "\(m): \(a.text)") }
        #expect(!a.text.contains("November 2026"), "\(a.text)")
        #expect(!a.text.contains("July 2026"), "\(a.text)")
        #expect(a.text.contains("a month left over on average") || a.text.contains("a month more than came in"), "\(a.text)")
        #expect(a.description.contains("from August to October"), "\(a.description)")
    }

    @Test func cashFlowEachMonthSinceAMonth() async throws {
        let (_, a) = try await Self.ask("cashFlow", "how much did I save each month since september")
        for m in ["September 2026", "October 2026", "November 2026", "December 2026 (so far)"] { #expect(a.text.contains(m), "\(m): \(a.text)") }
        #expect(!a.text.contains("August 2026"), "\(a.text)")
    }

    @Test func cashFlowSinceAMonthWithoutEachMonthIsATotal() async throws {
        let (_, a) = try await Self.ask("cashFlow", "how much did I save since september")
        #expect(a.text.hasPrefix("Since Sep 1"), "\(a.text)")
    }

    // MARK: Bills in a month ahead

    @Test func billsDueInAMonthAheadAreThatMonths() async throws {
        let (r, a) = try await Self.ask("upcoming", "what bills are due in january")
        #expect(r.month == MonthKey(year: 2027, month: 1))
        #expect(a.description == "Bills and card payments due in January")
        let rows = try #require(a.list?.rows)
        #expect(!rows.isEmpty)
        #expect(rows.allSatisfy { $0.detail.hasPrefix("Due Jan") }, "\(rows.map(\.detail))")
        let next = try await Self.read("what's due next month", "upcoming")
        #expect(next.month == MonthKey(year: 2027, month: 1))
        #expect(next.days == r.days)
    }

    /// "By the end of January" runs from today: December's bills are in it too.
    @Test func billsUntilAMonthKeepEverythingBefore() async throws {
        for words in ["what's due by the end of january", "what do I owe until january", "anything coming out over the next month"] {
            #expect(try await Self.read(words, "upcoming").month == nil, "\(words)")
        }
    }

    @Test func billsThisMonthStayTheRestOfIt() async throws {
        let r = try await Self.read("what's due this month", "upcoming")
        #expect(r.month == nil)
        #expect(r.days == 22)
    }

    @Test func theSentenceNamesTheMonthAhead() async throws {
        let qs = try await QuestionReadingTests.questions()
        let kind = try #require(QuestionKind.named("upcoming"))
        let r = await qs.read("what bills are due in january", for: kind, fill: nil)
        let said = qs.sentence(kind, r).map { part -> String in
            switch part { case .words(let w): return w; case .blank(let b): return b.text }
        }.joined()
        #expect(said == "What's due in January?", "\(said)")
    }

    // MARK: Vague recent words

    @Test func latelyIsTheLast30Days() async throws {
        let cases: [(String, String)] = [
            ("where has my money been going lately", "spendByCategory"),
            ("have I been spending a lot on groceries recently", "spendOn"),
            ("what am I spending on these days", "spendByCategory"),
        ]
        for (words, id) in cases {
            let r = try await Self.read(words, id)
            #expect(r.period?.range == DayRange(Self.d(2026, 11, 11), Self.today), "\(words)")
            #expect(r.period?.words == "in the last 30 days", "\(words)")
        }
    }
}

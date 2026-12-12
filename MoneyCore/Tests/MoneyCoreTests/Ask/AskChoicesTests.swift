import Foundation
import Testing
@testable import MoneyCore

/// Period, window and month choices turn into exact dates in code, not in the model.
@Suite("Ask choices")
struct AskChoicesTests {
    let today = DayKey(2026, 12, 10)

    func range(_ name: String) -> DayRange? { AskChoices.range(period: name, today: today, firstDay: nil) }

    @Test func lastMonthIsNovember() {
        #expect(range("lastMonth") == DayRange(DayKey(2026, 11, 1), DayKey(2026, 11, 30)))
    }

    @Test func last6MonthsAreFullMonths() {
        #expect(range("last6Months") == DayRange(DayKey(2026, 6, 1), DayKey(2026, 11, 30)))
    }

    @Test func last30DaysEndsToday() {
        #expect(range("last30Days") == DayRange(DayKey(2026, 11, 11), DayKey(2026, 12, 10)))
    }

    @Test func monthNamesPickLatest() {
        #expect(range("october") == DayRange(DayKey(2026, 10, 1), DayKey(2026, 10, 31)))
        #expect(range("december") == DayRange(DayKey(2026, 12, 1), DayKey(2026, 12, 10)))
        #expect(range("january") == DayRange(DayKey(2026, 1, 1), DayKey(2026, 1, 31)))
    }

    @Test func thisYearAndLastYear() {
        #expect(range("thisYear") == DayRange(DayKey(2026, 1, 1), DayKey(2026, 12, 10)))
        #expect(range("lastYear") == DayRange(DayKey(2025, 1, 1), DayKey(2025, 12, 31)))
    }

    @Test func allTimeStartsAtFirstTransaction() {
        #expect(AskChoices.range(period: "allTime", today: today, firstDay: DayKey(2024, 3, 5))
                == DayRange(DayKey(2024, 3, 5), today))
        #expect(range("allTime") == DayRange(DayKey(2026, 1, 1), today))
    }

    @Test func choiceValuesForgiveCaseAndSpaces() {
        #expect(range(" Last Month ") == range("lastMonth"))
        #expect(range(" LASTMONTH ") == range("lastMonth"))
        #expect(range("October 2026") == nil)
        #expect(range("free to spend") == nil)
        #expect(AskChoices.match(" Last Month ", in: ["lastMonth"]) == "lastMonth")
        #expect(AskChoices.match(" LASTmonth ", in: ["thisMonth", "lastMonth"]) == "lastMonth")
        #expect(AskChoices.match("free to spend", in: ["thisMonth"]) == nil)
    }

    @Test func fullMonthsLeavesOutCurrent() {
        let a = DayRange(DayKey(2026, 10, 15), DayKey(2026, 12, 10))
        #expect(AskChoices.fullMonths(in: a, today: today) == [MonthKey(year: 2026, month: 11)])
        let b = DayRange(DayKey(2026, 12, 1), DayKey(2026, 12, 10))
        #expect(AskChoices.fullMonths(in: b, today: today) == [])
        let c = DayRange(DayKey(2026, 6, 1), DayKey(2026, 11, 30))
        #expect(AskChoices.fullMonths(in: c, today: today).count == 6)
    }

    @Test func daysAheadReadsQuestion() {
        #expect(AskChoices.daysAhead(in: "what's due in the next 14 days") == 14)
        #expect(AskChoices.daysAhead(in: "bills over the next 3 weeks") == 21)
        #expect(AskChoices.daysAhead(in: "next 90 days") == 60)
        #expect(AskChoices.daysAhead(in: "what's due soon") == nil)
    }

    @Test func windowNames() {
        #expect(AskChoices.windowDays("next7Days") == 7)
        #expect(AskChoices.windowDays("next30Days") == 30)
        #expect(AskChoices.windowDays("next60Days") == 60)
        #expect(AskChoices.windowDays("bogus") == nil)
    }

    @Test func periodListHasEveryName() {
        let names = AskChoices.periods.map(\.name)
        #expect(names.count == 21)
        #expect(names.first == "thisMonth")
        #expect(names.last == "december")
        #expect(AskChoices.periods.allSatisfy { $0.about.split(separator: " ").count <= 6 })
        #expect(names.allSatisfy { range($0) != nil })
    }

    /// In early January the "last" periods reach back over the turn of the year.
    @Test func januaryRolloverReachesBackAYear() {
        let jan = DayKey(2027, 1, 5)
        func r(_ name: String) -> DayRange? { AskChoices.range(period: name, today: jan, firstDay: nil) }
        #expect(r("lastMonth") == DayRange(DayKey(2026, 12, 1), DayKey(2026, 12, 31)))
        #expect(r("last3Months") == DayRange(DayKey(2026, 10, 1), DayKey(2026, 12, 31)))
        #expect(r("last12Months") == DayRange(DayKey(2026, 1, 1), DayKey(2026, 12, 31)))
        #expect(r("lastYear") == DayRange(DayKey(2026, 1, 1), DayKey(2026, 12, 31)))
        #expect(r("thisYear") == DayRange(DayKey(2027, 1, 1), jan))
        // A month name means the latest one not after today: December is last month's, January is this one so far.
        #expect(r("december") == DayRange(DayKey(2026, 12, 1), DayKey(2026, 12, 31)))
        #expect(r("january") == DayRange(DayKey(2027, 1, 1), jan))
        #expect(AskChoices.fullMonths(in: r("last3Months")!, today: jan).count == 3)
    }

    /// On the 1st the current month has no days yet, but the periods still hold together.
    @Test func firstOfTheMonth() {
        let first = DayKey(2026, 12, 1)
        func r(_ name: String) -> DayRange? { AskChoices.range(period: name, today: first, firstDay: nil) }
        #expect(r("thisMonth") == DayRange(first, first))
        #expect(r("lastMonth") == DayRange(DayKey(2026, 11, 1), DayKey(2026, 11, 30)))
        #expect(r("last3Months") == DayRange(DayKey(2026, 9, 1), DayKey(2026, 11, 30)))
        #expect(r("last30Days") == DayRange(DayKey(2026, 11, 2), first))
        #expect(AskChoices.fullMonths(in: DayRange(first, first), today: first) == [])
        let jan1 = DayKey(2027, 1, 1)
        #expect(AskChoices.range(period: "lastMonth", today: jan1, firstDay: nil)
                == DayRange(DayKey(2026, 12, 1), DayKey(2026, 12, 31)))
        #expect(AskChoices.range(period: "lastYear", today: jan1, firstDay: nil)
                == DayRange(DayKey(2026, 1, 1), DayKey(2026, 12, 31)))
    }
}

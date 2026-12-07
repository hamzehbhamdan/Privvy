import Testing
@testable import MoneyCore

@Suite struct DayKeyTests {
    @Test func roundTripsEpochDays() {
        let d = DayKey(2026, 12, 4)
        #expect(DayKey(daysSinceEpoch: d.daysSinceEpoch) == d)
        #expect(DayKey(1970, 1, 1).daysSinceEpoch == 0)
    }

    @Test func weekdayAndArithmetic() {
        #expect(DayKey(2026, 12, 1).weekday == 2) // Tuesday
        #expect(DayKey(2026, 12, 31).adding(days: 1) == DayKey(2027, 1, 1))
        #expect(DayKey(2024, 3, 1).adding(days: -1) == DayKey(2024, 2, 29))
        #expect(DayKey(2026, 12, 4).days(since: DayKey(2026, 11, 4)) == 30)
        #expect(DayKey(2026, 1, 31).addingMonths(1) == DayKey(2026, 2, 28))
    }

    @Test func parsesISO() {
        #expect(DayKey(iso: "2026-11-30") == DayKey(2026, 11, 30))
        #expect(DayKey(iso: "2026-02-30") == nil)
        #expect(MonthKey(string: "2026-12")?.daysInMonth == 31)
    }
}

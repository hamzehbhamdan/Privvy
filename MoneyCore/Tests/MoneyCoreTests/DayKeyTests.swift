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

    /// Dollars become cents in one place: rounded to the cent, and nil for what cents can't hold, such as a budget
    /// typed with 20 digits, which used to stop the app.
    @Test func dollarsToCents() {
        #expect(Cents(dollars: 1_250.5) == 125_050)
        #expect(Cents(dollars: 0.125) == 13)
        #expect(Cents(dollars: 9e16) == 9_000_000_000_000_000_000)
        #expect(Double("99999999999999999999").flatMap(Cents.init(dollars:)) == nil)
        for dollars in [1e17, -1e300, .infinity, .nan] { #expect(Cents(dollars: dollars) == nil, "\(dollars)") }
    }
}

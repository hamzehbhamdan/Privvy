import Testing
import Foundation
@testable import MoneyCore

@Suite struct PayrollProjectorTests {
    func pay(_ day: DayKey, _ cents: Cents = 250_000, id: String? = nil, pending: Bool = false) -> Transaction {
        Fx.txn(id ?? "pay\(day.raw)", day, -cents, name: "ACME PAYROLL", category: .salary, pending: pending)
    }

    let semimonthly: [DayKey] = [
        DayKey(2026, 7, 15), DayKey(2026, 7, 31), DayKey(2026, 8, 14), DayKey(2026, 8, 31),
        DayKey(2026, 9, 15), DayKey(2026, 9, 30),
    ]

    @Test func calendarAssumptionsHold() {
        #expect(DayKey(2026, 8, 15).weekday == 6)    // Saturday: Aug payday rolls to Friday the 14th
        #expect(DayKey(2026, 11, 15).weekday == 0)   // Sunday: rolls to Friday the 13th
        #expect(DayKey(2026, 10, 31).weekday == 6)   // Saturday: last business day is the 30th
        #expect(PayrollProjector.semimonthlyPaydays(in: MonthKey(year: 2026, month: 8)) == [DayKey(2026, 8, 14), DayKey(2026, 8, 31)])
        #expect(PayrollProjector.semimonthlyPaydays(in: MonthKey(year: 2026, month: 11)) == [DayKey(2026, 11, 13), DayKey(2026, 11, 30)])
        #expect(PayrollProjector.lastBusinessDay(of: MonthKey(year: 2026, month: 10)) == DayKey(2026, 10, 30))
    }

    @Test func detectsSemimonthlyWithWeekendRollBack() {
        let p = PayrollProjector(transactions: semimonthly.map { pay($0) })
        #expect(p.schedule?.cadence == .semimonthly)
        #expect(p.schedule?.typicalCents == 250_000)
    }

    @Test func projectsRemainingSemimonthlyDepositsThisMonth() {
        let p = PayrollProjector(transactions: semimonthly.map { pay($0) })
        let oct = MonthKey(year: 2026, month: 10)
        // Nothing received yet in October.
        #expect(p.expected(month: oct, today: DayKey(2026, 10, 1)).map(\.day) == [DayKey(2026, 10, 15), DayKey(2026, 10, 30)])
        // October 15 arrived.
        let got = PayrollProjector(transactions: semimonthly.map { pay($0) } + [pay(DayKey(2026, 10, 15))])
        #expect(got.expected(month: oct, today: DayKey(2026, 10, 16)).map(\.day) == [DayKey(2026, 10, 30)])
        // November: the 15th is a Sunday, so the 13th.
        #expect(p.expected(month: MonthKey(year: 2026, month: 11), today: DayKey(2026, 11, 1)).map(\.day)
                == [DayKey(2026, 11, 13), DayKey(2026, 11, 30)])
    }

    @Test func earlyDepositForWeekendPaydayCountsAsReceived() {
        // Nov 15 is a Sunday (payday Fri the 13th); the paycheck arrived Thursday the 12th, still within tolerance.
        let early = PayrollProjector(transactions: semimonthly.map { pay($0) } + [pay(DayKey(2026, 11, 12))])
        let r = early.expected(month: MonthKey(year: 2026, month: 11), today: DayKey(2026, 11, 14))
        #expect(r.map(\.day) == [DayKey(2026, 11, 30)])
    }

    @Test func lateButRecentMissingDepositIsOverdueThenDropped() {
        let p = PayrollProjector(transactions: semimonthly.map { pay($0) })
        let oct = MonthKey(year: 2026, month: 10)
        let late = p.expected(month: oct, today: DayKey(2026, 10, 17))
        #expect(late.first?.day == DayKey(2026, 10, 15) && late.first?.isOverdue == true)
        #expect(p.expected(month: oct, today: DayKey(2026, 10, 25)).map(\.day) == [DayKey(2026, 10, 30)])
    }

    @Test func detectsBiweeklyAndProjectsAcrossMonthBoundary() {
        let start = DayKey(2026, 8, 7)                    // a Friday
        let days = (0..<6).map { start.adding(days: 14 * $0) }
        let p = PayrollProjector(transactions: days.map { pay($0, 180_000) })
        #expect(p.schedule?.cadence == .biweekly && p.schedule?.typicalCents == 180_000)
        let nov = p.expected(month: MonthKey(year: 2026, month: 11), today: DayKey(2026, 11, 1))
        // Last deposit Oct 16; then Oct 30, Nov 13, Nov 27.
        #expect(days.last == DayKey(2026, 10, 16))
        #expect(nov.map(\.day) == [DayKey(2026, 11, 13), DayKey(2026, 11, 27)])
    }

    @Test func biweeklyThreePayMonth() {
        let start = DayKey(2026, 1, 2)
        let days = (0..<6).map { start.adding(days: 14 * $0) }          // through Mar 13
        let p = PayrollProjector(transactions: days.map { pay($0) })
        let r = p.expected(month: MonthKey(year: 2026, month: 7), today: DayKey(2026, 7, 1))
        #expect(r.count == 2 || r.count == 3)
        #expect(r.allSatisfy { ($0.day.days(since: start) % 14) == 0 })
    }

    @Test func detectsMonthlyOnFixedDay() {
        let deposits = [DayKey(2026, 8, 3), DayKey(2026, 9, 3), DayKey(2026, 10, 2)].map { pay($0, 400_000) }   // Oct 3 is a Saturday
        let p = PayrollProjector(transactions: deposits + [pay(DayKey(2026, 7, 3), 400_000)])
        #expect(p.schedule?.cadence == .monthly)
        #expect(p.expected(month: MonthKey(year: 2026, month: 11), today: DayKey(2026, 11, 1)).map(\.day) == [DayKey(2026, 11, 3)])
        // A payday that falls on a weekend rolls back: Oct 3, 2026 is a Saturday, so Friday the 2nd.
        #expect(DayKey(2026, 10, 3).weekday == 6)
        let earlier = PayrollProjector(transactions: [DayKey(2026, 6, 3), DayKey(2026, 7, 3), DayKey(2026, 8, 3), DayKey(2026, 9, 3)].map { pay($0) })
        #expect(earlier.expected(month: MonthKey(year: 2026, month: 10), today: DayKey(2026, 10, 1)).map(\.day) == [DayKey(2026, 10, 2)])
    }

    @Test func detectsMonthlyOnLastBusinessDay() {
        let deposits = [DayKey(2026, 7, 31), DayKey(2026, 8, 31), DayKey(2026, 9, 30)].map { pay($0, 500_000) }
        let p = PayrollProjector(transactions: deposits)
        #expect(p.schedule?.cadence == .monthly && p.schedule?.monthlyDay == nil)
        #expect(p.expected(month: MonthKey(year: 2026, month: 10), today: DayKey(2026, 10, 1)).map(\.day) == [DayKey(2026, 10, 30)])
    }

    @Test func typicalAmountIsMedianOfLastThree() {
        let amounts: [Cents] = [100_000, 900_000, 250_000, 260_000, 240_000, 250_000]
        let txns = zip(semimonthly, amounts).map { pay($0, $1) }
        #expect(PayrollProjector(transactions: txns).schedule?.typicalCents == 250_000)
    }

    @Test func splitDirectDepositsSumPerDay() {
        let txns = semimonthly.flatMap { [pay($0, 150_000, id: "a\($0.raw)"), pay($0, 100_000, id: "b\($0.raw)")] }
        let p = PayrollProjector(transactions: txns)
        #expect(p.schedule?.cadence == .semimonthly && p.schedule?.typicalCents == 250_000)
    }

    @Test func noScheduleWhenTooFewOrIrregular() {
        #expect(PayrollProjector(transactions: []).schedule == nil)
        #expect(PayrollProjector(transactions: [pay(DayKey(2026, 8, 3))]).schedule == nil)
        let irregular = [DayKey(2026, 8, 3), DayKey(2026, 8, 20), DayKey(2026, 10, 2)].map { pay($0) }
        let p = PayrollProjector(transactions: irregular)
        #expect(p.schedule == nil)
        #expect(p.expected(month: MonthKey(year: 2026, month: 11), today: DayKey(2026, 11, 1)).isEmpty)
    }

    @Test func ignoresNonSalaryAndOutflows() {
        let other = semimonthly.map { Fx.txn("o\($0.raw)", $0, -250_000, name: "Side Gig", category: .contractor) }
        let outflows = semimonthly.map { Fx.txn("x\($0.raw)", $0, 250_000, name: "Payroll Reversal", category: .salary) }
        #expect(PayrollProjector(transactions: other + outflows).schedule == nil)
    }

    @Test func pendingDepositCountsAsReceivedButNotForDetection() {
        let history = semimonthly.map { pay($0) }
        let p = PayrollProjector(transactions: history + [pay(DayKey(2026, 10, 15), pending: true)])
        #expect(p.schedule?.cadence == .semimonthly)
        #expect(p.expected(month: MonthKey(year: 2026, month: 10), today: DayKey(2026, 10, 15)).map(\.day) == [DayKey(2026, 10, 30)])
    }

    @Test func leapFebruaryLastBusinessDay() {
        // Feb 29, 2028 is a Tuesday.
        #expect(PayrollProjector.lastBusinessDay(of: MonthKey(year: 2028, month: 2)) == DayKey(2028, 2, 29))
        #expect(PayrollProjector.lastBusinessDay(of: MonthKey(year: 2026, month: 2)) == DayKey(2026, 2, 27))   // Feb 28 2026 is Saturday
    }
}

import Testing
import Foundation
@testable import MoneyCore

@Suite struct RecurringDetectorTests {
    func charges(_ name: String, _ cents: Cents, _ days: [DayKey], category: CategoryID? = .software) -> [Transaction] {
        days.map { Fx.txn("\(name)-\($0.raw)", $0, cents, name: name, category: category) }
    }

    @Test func monthlySubscriptionIsDetectedAndFlagged() {
        let txns = charges("NETFLIX.COM", 1_599, [DayKey(2026, 8, 5), DayKey(2026, 9, 5), DayKey(2026, 10, 5), DayKey(2026, 11, 5)])
        let r = RecurringDetector.detect(txns, today: DayKey(2026, 11, 20))
        #expect(r.count == 1)
        let s = r[0]
        #expect(s.cadence == .monthly && s.typicalCents == 1_599 && s.source == .local && s.direction == .outflow)
        #expect(s.lastDay == DayKey(2026, 11, 5) && s.nextDay == DayKey(2026, 12, 5))
        #expect(s.isSubscription && s.isActive && !s.amountVaries)
        #expect(s.id == "local:netflix")
    }

    @Test func varyingAmountIsNotASubscriptionEvenIfKnown() {
        let txns = charges("Apple.com/bill", 999, [DayKey(2026, 9, 3)]) + charges("Apple.com/bill", 1_099, [DayKey(2026, 10, 3)])
            + charges("Apple.com/bill", 999, [DayKey(2026, 11, 3)])
        let s = RecurringDetector.detect(txns, today: DayKey(2026, 11, 10))[0]
        #expect(s.amountVaries && !s.isSubscription)
        #expect(s.typicalCents == 999)
    }

    @Test func unknownStableMerchantIsRecurringButNotSubscription() {
        let txns = charges("Acme Storage", 4_500, [DayKey(2026, 9, 1), DayKey(2026, 10, 1), DayKey(2026, 11, 1)], category: .household)
        let s = RecurringDetector.detect(txns, today: DayKey(2026, 11, 2))[0]
        #expect(!s.isSubscription && !s.amountVaries && s.categoryID == .household)
    }

    @Test func weeklyBiweeklyYearly() {
        let weekly = charges("Weekly Co", 2_000, (0..<4).map { DayKey(2026, 10, 1).adding(days: 7 * $0) })
        let bi = charges("Bi Co", 3_000, (0..<3).map { DayKey(2026, 10, 1).adding(days: 14 * $0) })
        let yearly = charges("Annual Co", 12_000, [DayKey(2024, 6, 15), DayKey(2025, 6, 15)])
        let r = RecurringDetector.detect(weekly + bi + yearly, today: DayKey(2026, 10, 25))
        let byID = Dictionary(uniqueKeysWithValues: r.map { ($0.id, $0) })
        #expect(byID["local:weekly co"]?.cadence == .weekly)
        #expect(byID["local:weekly co"]?.nextDay == DayKey(2026, 10, 29))
        #expect(byID["local:bi co"]?.cadence == .biweekly && byID["local:bi co"]?.nextDay == DayKey(2026, 11, 12))
        #expect(byID["local:annual co"]?.cadence == .yearly && byID["local:annual co"]?.nextDay == DayKey(2026, 6, 15))
        #expect(byID["local:annual co"]?.isActive == true)          // within the 182-day grace
        let later = RecurringDetector.detect(yearly, today: DayKey(2027, 1, 1))
        #expect(later.first?.isActive == false)
    }

    @Test(arguments: [(24, false), (25, true), (35, true), (36, false), (6, true), (8, true), (9, false),
                      (13, true), (15, true), (16, false), (349, false), (350, true), (380, true), (381, false)])
    func gapBoundaries(gap: Int, recurring: Bool) {
        let a = DayKey(2025, 1, 10)
        let txns = charges("Edge Co", 1_000, [a, a.adding(days: gap)])
        #expect(RecurringDetector.detect(txns, today: a.adding(days: gap)).isEmpty == !recurring)
    }

    @Test func amountsBeyondFifteenPercentAreExcluded() {
        let base = [DayKey(2026, 8, 1), DayKey(2026, 9, 1), DayKey(2026, 10, 1)]
        let ok = charges("Gym", 5_000, base).enumerated().map { i, t in var c = t; c.amountCents = [5_000, 5_700, 4_400][i]; return c }
        #expect(RecurringDetector.detect(ok, today: DayKey(2026, 10, 2)).count == 1)
        var bad = ok
        bad[1].amountCents = 9_000
        bad[2].amountCents = 2_000
        #expect(RecurringDetector.detect(bad, today: DayKey(2026, 10, 2)).isEmpty)
    }

    @Test func leapYearMonthEndsClampAndDoNotDrift() {
        let jan = charges("Rent Co", 100_000, [DayKey(2024, 1, 31), DayKey(2024, 2, 29), DayKey(2024, 3, 31)], category: .household)
        #expect(RecurringDetector.detect(jan, today: DayKey(2024, 4, 1))[0].nextDay == DayKey(2024, 4, 30))
        let feb = charges("Rent Co", 100_000, [DayKey(2024, 12, 31), DayKey(2025, 1, 31), DayKey(2025, 2, 28)], category: .household)
        #expect(RecurringDetector.detect(feb, today: DayKey(2025, 3, 1))[0].nextDay == DayKey(2025, 3, 31))
    }

    @Test func leapDayYearly() {
        let y = charges("Leap Co", 9_900, [DayKey(2024, 2, 29), DayKey(2025, 2, 28)])
        let s = RecurringDetector.detect(y, today: DayKey(2025, 3, 1))[0]
        #expect(s.cadence == .yearly && s.nextDay == DayKey(2026, 2, 28))
        #expect(RecurringDetector.nextDay(after: DayKey(2027, 2, 28), cadence: .yearly, anchorDay: 29) == DayKey(2028, 2, 29))
    }

    @Test func activeUsesHalfCadenceGrace() {
        let txns = charges("Grace Co", 1_000, [DayKey(2026, 8, 1), DayKey(2026, 9, 1), DayKey(2026, 10, 1)])
        // next = Nov 1; grace = 15 days.
        #expect(RecurringDetector.detect(txns, today: DayKey(2026, 11, 16))[0].isActive)
        #expect(!RecurringDetector.detect(txns, today: DayKey(2026, 11, 17))[0].isActive)
    }

    @Test func ignoresPendingInflowsAndTransfers() {
        let pend = (0..<3).map { Fx.txn("p\($0)", DayKey(2026, 8, 1).addingMonths($0), 1_000, name: "Pending Co", pending: true) }
        let inflow = (0..<3).map { Fx.txn("i\($0)", DayKey(2026, 8, 1).addingMonths($0), -1_000, name: "Refund Co") }
        let xfer = charges("Move Money", 50_000, [DayKey(2026, 8, 1), DayKey(2026, 9, 1)], category: .transfer)
        let cardPay = (0..<3).map { Fx.txn("c\($0)", DayKey(2026, 8, 1).addingMonths($0), 7_000, name: "Card Pay",
                                           detailed: "LOAN_PAYMENTS_CREDIT_CARD_PAYMENT") }
        #expect(RecurringDetector.detect(pend + inflow + xfer + cardPay, today: DayKey(2026, 11, 1)).isEmpty)
    }

    @Test func sameDayDoubleChargeDoesNotBreakTheStream() {
        var txns = charges("Dup Co", 1_000, [DayKey(2026, 8, 1), DayKey(2026, 9, 1), DayKey(2026, 10, 1)])
        txns.append(Fx.txn("dup", DayKey(2026, 9, 1), 1_000, name: "Dup Co"))
        let s = RecurringDetector.detect(txns, today: DayKey(2026, 10, 2))
        #expect(s.count == 1 && s[0].cadence == .monthly)
    }

    @Test func singleChargeIsNotRecurring() {
        #expect(RecurringDetector.detect(charges("Once Co", 1_000, [DayKey(2026, 8, 1)]), today: DayKey(2026, 9, 1)).isEmpty)
    }

    @Test func medianHelper() {
        #expect(RecurringDetector.median([3, 1, 2]) == 2)
        #expect(RecurringDetector.median([1, 2, 3, 4]) == 3)   // 2.5 rounds half up
        #expect(RecurringDetector.median([]) == 0)
    }

    @Test func knownSubscriptionsAndAITools() {
        for m in ["NETFLIX.COM", "Spotify USA", "Disney+", "OpenAI *ChatGPT Subscr", "ANTHROPIC", "Claude.ai", "Cursor", "Perplexity AI",
                  "Notion Labs", "Amazon Prime*2K4HD", "Microsoft 365", "Google One", "Adobe Systems", "NYTimes"] {
            #expect(KnownSubscriptions.matches(m), "\(m)")
        }
        #expect(!KnownSubscriptions.matches("Maxim Cafe"))      // "max" must be a whole word
        #expect(!KnownSubscriptions.matches("Corner Deli"))
        #expect(KnownSubscriptions.isAITool("OPENAI *CHATGPT SUBSCR"))
        #expect(KnownSubscriptions.isAITool("Claude.ai Subscription"))
        #expect(KnownSubscriptions.isAITool("Cursor"))
        #expect(!KnownSubscriptions.isAITool("Netflix"))
    }
}

@Suite struct RecurringScheduleTests {
    func stream(_ id: String, _ cadence: Cadence, next: DayKey, cents: Cents = 1_000, active: Bool = true,
                merchant: String = "Acme") -> RecurringStream {
        RecurringStream(id: id, merchant: merchant, cadence: cadence, typicalCents: cents, lastDay: next.adding(days: -cadence.approxDays),
                        nextDay: next, isActive: active, source: .local)
    }

    @Test func upcomingProjectsInsideWindowAndSorts() {
        let today = DayKey(2026, 12, 6)
        let streams = [
            stream("m", .monthly, next: DayKey(2026, 12, 10)),
            stream("w", .weekly, next: DayKey(2026, 12, 8), cents: 500),
            stream("off", .monthly, next: DayKey(2026, 12, 9), active: false),
            stream("far", .yearly, next: DayKey(2027, 6, 1)),
        ]
        let r = RecurringSchedule.upcoming(streams, from: today, days: 14)
        #expect(r.map { "\($0.stream.id)@\($0.day)" } == ["w@2026-12-08", "m@2026-12-10", "w@2026-12-15"])
        #expect(RecurringSchedule.upcoming(streams, from: today, days: 40).filter { $0.stream.id == "m" }.map(\.day)
                == [DayKey(2026, 12, 10), DayKey(2027, 1, 10)])
    }

    @Test func upcomingWindowEdgesAreInclusiveAndPastDropped() {
        let today = DayKey(2026, 12, 6)
        let s = [stream("a", .monthly, next: DayKey(2026, 12, 6)), stream("b", .monthly, next: DayKey(2026, 12, 16)),
                 stream("c", .monthly, next: DayKey(2026, 12, 5))]
        let r = RecurringSchedule.upcoming(s, from: today, days: 10)
        #expect(Set(r.map(\.stream.id)) == ["a", "b"])
    }

    @Test func upcomingMonthlyDoesNotDriftThroughShortMonths() {
        let s = stream("m", .monthly, next: DayKey(2026, 1, 31))
        let r = RecurringSchedule.upcoming([s], from: DayKey(2026, 1, 1), days: 120)
        #expect(r.map(\.day) == [DayKey(2026, 1, 31), DayKey(2026, 2, 28), DayKey(2026, 3, 31), DayKey(2026, 4, 30)])
    }

    @Test func monthStatusMatchesTheClosestDueDayAndTwentyFivePercent() {
        let s = stream("netflix", .monthly, next: DayKey(2026, 12, 10), cents: 1_599, merchant: "Netflix")
        let m = MonthKey(year: 2026, month: 12)
        let paid = Fx.txn("p", DayKey(2026, 12, 8), 1_599, name: "NETFLIX.COM")
        let r = RecurringSchedule.monthStatus([s], month: m, transactions: [paid], today: DayKey(2026, 12, 12))
        #expect(r.count == 1 && r[0].paid?.id == "p" && r[0].state == .paid && r[0].expectedDay == DayKey(2026, 12, 10))

        // A week late still pays Dec 10: it's closer to it than to Jan 10.
        let late = Fx.txn("l", DayKey(2026, 12, 17), 1_599, name: "Netflix")
        #expect(RecurringSchedule.monthStatus([s], month: m, transactions: [late], today: DayKey(2026, 12, 20))[0].paid?.id == "l")
        // Dec 26 is closer to Jan 10, so it doesn't pay December.
        let next = Fx.txn("n", DayKey(2026, 12, 26), 1_599, name: "Netflix")
        #expect(RecurringSchedule.monthStatus([s], month: m, transactions: [next], today: DayKey(2026, 12, 27))[0].paid == nil)

        let pricey = Fx.txn("x", DayKey(2026, 12, 10), 2_100, name: "Netflix")        // +31%
        #expect(RecurringSchedule.monthStatus([s], month: m, transactions: [pricey], today: DayKey(2026, 12, 12))[0].paid == nil)
        let ok = Fx.txn("y", DayKey(2026, 12, 10), 1_990, name: "Netflix")            // +24%
        #expect(RecurringSchedule.monthStatus([s], month: m, transactions: [ok], today: DayKey(2026, 12, 12))[0].paid?.id == "y")

        let other = Fx.txn("o", DayKey(2026, 12, 10), 1_599, name: "Hulu")
        #expect(RecurringSchedule.monthStatus([s], month: m, transactions: [other], today: DayKey(2026, 12, 12))[0].paid == nil)
    }

    @Test func monthStatusStates() {
        let s = stream("a", .monthly, next: DayKey(2026, 12, 10))
        let m = MonthKey(year: 2026, month: 12)
        #expect(RecurringSchedule.monthStatus([s], month: m, transactions: [], today: DayKey(2026, 12, 6))[0].state == .upcoming)
        #expect(RecurringSchedule.monthStatus([s], month: m, transactions: [], today: DayKey(2026, 12, 15))[0].state == .upcoming)
        #expect(RecurringSchedule.monthStatus([s], month: m, transactions: [], today: DayKey(2026, 12, 16))[0].state == .overdue)
    }

    @Test func monthStatusHandlesWeeklyOnceEachAndYearlyOnlyInItsMonth() {
        let w = stream("w", .weekly, next: DayKey(2026, 12, 7), cents: 500, merchant: "Weekly")
        let m = MonthKey(year: 2026, month: 12)
        let paid = Fx.txn("w1", DayKey(2026, 12, 7), 500, name: "Weekly")
        let r = RecurringSchedule.monthStatus([w], month: m, transactions: [paid], today: DayKey(2026, 12, 20))
        #expect(r.map(\.expectedDay) == [7, 14, 21, 28].map { DayKey(2026, 12, $0) })
        #expect(r.filter { $0.paid != nil }.count == 1)       // one transaction never pays two weeks

        let y = stream("y", .yearly, next: DayKey(2027, 6, 15))
        #expect(RecurringSchedule.monthStatus([y], month: m, transactions: [], today: DayKey(2026, 12, 1)).isEmpty)
        #expect(RecurringSchedule.monthStatus([y], month: MonthKey(year: 2026, month: 6), transactions: [], today: DayKey(2026, 5, 1)).count == 1)
    }

    @Test func monthStatusClampsShortMonths() {
        let s = stream("a", .monthly, next: DayKey(2026, 1, 31))
        #expect(RecurringSchedule.monthStatus([s], month: MonthKey(year: 2026, month: 2), transactions: [], today: DayKey(2026, 2, 1))[0].expectedDay == DayKey(2026, 2, 28))
    }
}

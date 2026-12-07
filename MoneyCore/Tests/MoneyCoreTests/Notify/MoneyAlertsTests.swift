import Foundation
import Testing
@testable import MoneyCore

@Suite struct MoneyAlertsTests {
    typealias F = NotifyFixtures
    static let since = DayKey(2026, 12, 1)

    static func only(_ kind: MoneyAlert.Kind) -> AlertSettings { AlertSettings(kinds: [kind]) }

    // MARK: Large charges

    @Test func largeChargeThresholdIsInclusive() {
        let txns = [F.charge("under", DayKey(2026, 12, 3), 49_999, "Store"),
                    F.charge("exact", DayKey(2026, 12, 4), 50_000, "Store"),
                    F.charge("refund", DayKey(2026, 12, 5), -90_000, "Store")]
        let alerts = MoneyAlerts.detect(F.insights(txns), settings: AlertSettings(), since: Self.since)
        #expect(alerts.map(\.id) == ["charge:exact"])
        #expect(alerts[0].kind == .largeCharge)
        #expect(alerts[0].title == "Large charge")
        #expect(alerts[0].cents == 50_000)
        #expect(alerts[0].transactionID == "exact")
    }

    @Test func usualBillsAreNotLargeCharges() {
        let rent = F.stream("Oakwood Apartments", cents: 185_000, last: DayKey(2026, 11, 1))
        let usual = [F.charge("rent", DayKey(2026, 12, 1), 185_000, "Oakwood Apartments")]
        #expect(MoneyAlerts.detect(F.insights(usual, streams: [rent]), settings: Self.only(.largeCharge), since: Self.since).isEmpty)
        // Well above the usual amount is still worth a look.
        let higher = [F.charge("rent", DayKey(2026, 12, 1), 240_000, "Oakwood Apartments")]
        #expect(MoneyAlerts.detect(F.insights(higher, streams: [rent]), settings: Self.only(.largeCharge), since: Self.since)
            .map(\.id) == ["charge:rent"])
    }

    @Test func customThresholdAndBody() {
        let txns = [F.charge("t", DayKey(2026, 12, 3), 124_000, "Apple Store")]
        let a = MoneyAlerts.detect(F.insights(txns), settings: AlertSettings(largeChargeCents: 100_000), since: Self.since)
        #expect(a.first?.body == "$1,240.00 at Apple Store on Sapphire Card.")
        #expect(MoneyAlerts.detect(F.insights(txns), settings: AlertSettings(largeChargeCents: 200_000), since: Self.since).isEmpty)
    }

    @Test func bodiesNeverContainTheAccountMask() {
        let txns = [F.charge("t", DayKey(2026, 12, 3), 124_000, "Apple Store")]
        let a = MoneyAlerts.detect(F.insights(txns), settings: AlertSettings(), since: Self.since)
        #expect(!a.isEmpty)
        for alert in a { #expect(!alert.body.contains("4242") && !alert.body.contains("••")) }
    }

    @Test func pendingAndPostedShareAnId() {
        let pending = [F.charge("pend-1", DayKey(2026, 12, 3), 80_000, "Apple Store", pending: true)]
        let posted = [F.charge("post-1", DayKey(2026, 12, 4), 80_000, "Apple Store", pendingID: "pend-1")]
        let a = MoneyAlerts.detect(F.insights(pending), settings: AlertSettings(), since: Self.since)
        let b = MoneyAlerts.detect(F.insights(posted), settings: AlertSettings(), since: Self.since)
        #expect(a.map(\.id) == ["charge:pend-1"])
        #expect(b.map(\.id) == ["charge:pend-1"])
        // Both present in one ledger still gives one alert, and it points at the posted row.
        let both = MoneyAlerts.detect(F.insights(pending + posted), settings: AlertSettings(), since: Self.since)
        #expect(both.count == 1)
        #expect(both[0].transactionID == "post-1")
    }

    @Test func nonSpendingRowsAndHiddenAccountsAreIgnored() {
        var hidden = Account(id: "hid", itemID: "item", name: "Old", kind: .depository)
        hidden.isHidden = true
        let txns = [F.charge("pay", DayKey(2026, 12, 3), 90_000, "Card payment", category: .cardPayment),
                    F.charge("xfer", DayKey(2026, 12, 3), 90_000, "Move", category: .transfer),
                    F.charge("hid", DayKey(2026, 12, 3), 90_000, "Store", account: "hid")]
        let alerts = MoneyAlerts.detect(F.insights(txns, accounts: [F.account, hidden]), settings: AlertSettings(), since: Self.since)
        #expect(alerts.isEmpty)
    }

    // MARK: Unusual charges

    static func history(_ count: Int, cents: Cents = 4_000, merchant: String = "Costco") -> [Transaction] {
        (0..<count).map { F.charge("h\($0)", DayKey(2026, 6, 1 + $0 * 7), cents, merchant, category: .groceries) }
    }

    @Test func unusualNeedsThreePriorCharges() {
        let big = F.charge("big", DayKey(2026, 12, 3), 15_000, "Costco", category: .groceries)
        let settings = Self.only(.unusualCharge)
        let two = MoneyAlerts.detect(F.insights(Self.history(2) + [big]), settings: settings, since: Self.since)
        #expect(two.isEmpty)
        let three = MoneyAlerts.detect(F.insights(Self.history(3) + [big]), settings: settings, since: Self.since)
        #expect(three.map(\.id) == ["charge:big"])
        #expect(three[0].kind == .unusualCharge)
        #expect(three[0].body == "$150.00 at Costco on Sapphire Card, about 4 times your usual $40.00.")
    }

    @Test func unusualNeedsThreeTimesTheMedianAndFiftyDollars() {
        let settings = Self.only(.unusualCharge)
        let h = Self.history(4)
        let justUnder = F.charge("u", DayKey(2026, 12, 3), 11_999, "Costco")
        #expect(MoneyAlerts.detect(F.insights(h + [justUnder]), settings: settings, since: Self.since).isEmpty)
        let exact = F.charge("e", DayKey(2026, 12, 3), 12_000, "Costco")
        #expect(MoneyAlerts.detect(F.insights(h + [exact]), settings: settings, since: Self.since).count == 1)
        // Triple the median but under $50.
        let small = Self.history(4, cents: 1_000, merchant: "Cafe") + [F.charge("s", DayKey(2026, 12, 3), 4_900, "Cafe")]
        #expect(MoneyAlerts.detect(F.insights(small), settings: settings, since: Self.since).isEmpty)
    }

    @Test func unusualIgnoresChargesOlderThanAYear() {
        let old = (0..<4).map { F.charge("o\($0)", DayKey(2025, 6, 1 + $0), 4_000, "Costco") }
        let big = F.charge("big", DayKey(2026, 12, 3), 15_000, "Costco")
        #expect(MoneyAlerts.detect(F.insights(old + [big]), settings: Self.only(.unusualCharge), since: Self.since).isEmpty)
    }

    @Test func largeWinsOverUnusual() {
        let big = F.charge("big", DayKey(2026, 12, 3), 60_000, "Costco")
        let a = MoneyAlerts.detect(F.insights(Self.history(4) + [big]), settings: AlertSettings(), since: Self.since)
        #expect(a.count == 1)
        #expect(a[0].kind == .largeCharge)
        // With large turned off the same row is reported as unusual.
        let b = MoneyAlerts.detect(F.insights(Self.history(4) + [big]), settings: Self.only(.unusualCharge), since: Self.since)
        #expect(b.map(\.kind) == [.unusualCharge])
    }

    // MARK: New subscriptions

    static let anchor = F.charge("old", DayKey(2026, 3, 1), 1_000, "Bakery")   // gives the ledger history

    @Test func newSubscriptionIsDetected() {
        let txns = [Self.anchor,
                    F.charge("n1", DayKey(2026, 11, 3), 1_549, "Netflix", category: .entertainment),
                    F.charge("n2", DayKey(2026, 12, 3), 1_549, "Netflix", category: .entertainment)]
        let stream = F.stream("Netflix", cents: 1_549, last: DayKey(2026, 12, 3))
        let a = MoneyAlerts.detect(F.insights(txns, streams: [stream]), settings: AlertSettings(), since: Self.since)
        #expect(a.map(\.id) == ["sub:netflix"])
        #expect(a[0].kind == .newSubscription)
        #expect(a[0].title == "New subscription")
        #expect(a[0].body == "Netflix looks like a new subscription: $15.49 a month.")
        #expect(a[0].transactionID == "n2")
    }

    @Test func oldSubscriptionAndThinHistoryAreNotNew() {
        let old = [Self.anchor,
                   F.charge("n0", DayKey(2026, 5, 3), 1_549, "Netflix"), F.charge("n1", DayKey(2026, 11, 3), 1_549, "Netflix"),
                   F.charge("n2", DayKey(2026, 12, 3), 1_549, "Netflix")]
        let stream = F.stream("Netflix", cents: 1_549, last: DayKey(2026, 12, 3))
        #expect(MoneyAlerts.detect(F.insights(old, streams: [stream]), settings: AlertSettings(), since: Self.since).isEmpty)
        // No history before the first charge: cannot tell it is new.
        let thin = [F.charge("n1", DayKey(2026, 11, 3), 1_549, "Netflix"), F.charge("n2", DayKey(2026, 12, 3), 1_549, "Netflix")]
        #expect(MoneyAlerts.detect(F.insights(thin, streams: [stream]), settings: AlertSettings(), since: Self.since).isEmpty)
    }

    @Test func newSubscriptionIdIsStableAcrossLocalDetectorRuns() {
        let txns = [Self.anchor,
                    F.charge("n1", DayKey(2026, 11, 3), 1_549, "Netflix"), F.charge("n2", DayKey(2026, 12, 3), 1_549, "Netflix")]
        let local = RecurringDetector.detect(txns, today: F.today)
        #expect(local.contains { $0.merchant == "Netflix" })
        let ids = MoneyAlerts.detect(F.insights(txns, streams: local), settings: AlertSettings(), since: Self.since).map(\.id)
        let again = MoneyAlerts.detect(F.insights(txns + [Self.anchor.with(id: "extra")], streams: local),
                                       settings: AlertSettings(), since: Self.since).map(\.id)
        #expect(ids == ["sub:netflix"])
        #expect(again == ids)
    }

    // MARK: Price increases

    static func priceLedger(from old: Cents, to new: Cents, varies: Bool = false) -> Insights {
        let txns = [F.charge("a", DayKey(2026, 9, 5), old, "Netflix"), F.charge("b", DayKey(2026, 10, 5), old, "Netflix"),
                    F.charge("c", DayKey(2026, 11, 5), old, "Netflix"), F.charge("d", DayKey(2026, 12, 5), new, "Netflix")]
        return F.insights(txns, streams: [F.stream("Netflix", cents: old, last: DayKey(2026, 12, 5), varies: varies)])
    }

    @Test func priceIncreaseIsDetected() {
        let a = MoneyAlerts.detect(Self.priceLedger(from: 1_549, to: 1_799), settings: Self.only(.priceIncrease), since: Self.since)
        #expect(a.map(\.id) == ["price:netflix:2026-12-05"])
        #expect(a[0].title == "Price increase")
        #expect(a[0].body == "Netflix went from $15.49 to $17.99 a month.")
        #expect(a[0].cents == 1_799)
        #expect(a[0].transactionID == "d")
    }

    @Test func priceIncreaseNeedsFivePercentAndADollar() {
        let s = Self.only(.priceIncrease)
        // $20.00 to $20.99: under $1 and under 5%.
        #expect(MoneyAlerts.detect(Self.priceLedger(from: 2_000, to: 2_099), settings: s, since: Self.since).isEmpty)
        // $10.00 to $10.60: 6% but only 60 cents.
        #expect(MoneyAlerts.detect(Self.priceLedger(from: 1_000, to: 1_060), settings: s, since: Self.since).isEmpty)
        // $100.00 to $104.99: over $1 but under 5%.
        #expect(MoneyAlerts.detect(Self.priceLedger(from: 10_000, to: 10_499), settings: s, since: Self.since).isEmpty)
        // $100.00 to $105.00: exactly 5%.
        #expect(MoneyAlerts.detect(Self.priceLedger(from: 10_000, to: 10_500), settings: s, since: Self.since).count == 1)
        // $10.00 to $11.00: exactly $1 and 10%.
        #expect(MoneyAlerts.detect(Self.priceLedger(from: 1_000, to: 1_100), settings: s, since: Self.since).count == 1)
        // A drop never alerts.
        #expect(MoneyAlerts.detect(Self.priceLedger(from: 1_799, to: 1_549), settings: s, since: Self.since).isEmpty)
    }

    @Test func billsThatChangeEveryMonthNeverGetPriceAlerts() {
        let txns = [F.charge("a", DayKey(2026, 9, 5), 7_985, "Lakeview Electric"),
                    F.charge("b", DayKey(2026, 10, 5), 8_210, "Lakeview Electric"),
                    F.charge("c", DayKey(2026, 11, 5), 7_720, "Lakeview Electric"),
                    F.charge("d", DayKey(2026, 12, 5), 8_407, "Lakeview Electric")]
        let ins = F.insights(txns, streams: [F.stream("Lakeview Electric", cents: 8_000, last: DayKey(2026, 12, 5))])
        #expect(!MoneyAlerts.detect(ins, settings: AlertSettings(), since: Self.since).contains { $0.kind == .priceIncrease })
    }

    @Test func steadyPriceThatRoseAlertsEvenWhenTheStreamNowReadsAsVarying() {
        let a = MoneyAlerts.detect(Self.priceLedger(from: 1_549, to: 1_999, varies: true), settings: AlertSettings(), since: Self.since)
        #expect(a.contains { $0.kind == .priceIncrease })
    }

    // MARK: Settings and since

    @Test func disabledKindsReturnNothing() {
        let txns = [F.charge("big", DayKey(2026, 12, 3), 90_000, "Apple Store")]
        let none = MoneyAlerts.detect(F.insights(txns), settings: AlertSettings(kinds: []), since: Self.since)
        #expect(none.isEmpty)
        let wrong = MoneyAlerts.detect(F.insights(txns), settings: Self.only(.priceIncrease), since: Self.since)
        #expect(wrong.isEmpty)
        #expect(MoneyAlerts.detect(Self.priceLedger(from: 1_549, to: 1_799), settings: Self.only(.largeCharge), since: Self.since).isEmpty)
    }

    @Test func sinceFiltersOldActivityAndResultsAreNewestFirst() {
        let txns = [F.charge("a", DayKey(2026, 11, 28), 90_000, "Store"), F.charge("b", DayKey(2026, 12, 2), 60_000, "Store"),
                    F.charge("c", DayKey(2026, 12, 5), 70_000, "Store")]
        let insights = F.insights(txns)
        #expect(MoneyAlerts.detect(insights, settings: AlertSettings(), since: Self.since).map(\.id) == ["charge:c", "charge:b"])
        #expect(MoneyAlerts.detect(insights, settings: AlertSettings(), since: DayKey(2026, 12, 5)).map(\.id) == ["charge:c"])
        #expect(MoneyAlerts.detect(insights, settings: AlertSettings(), since: DayKey(2026, 12, 6)).isEmpty)
        // Price increase older than `since` is dropped too.
        #expect(MoneyAlerts.detect(Self.priceLedger(from: 1_549, to: 1_799), settings: AlertSettings(), since: DayKey(2026, 12, 6)).isEmpty)
    }
}

private extension Transaction {
    func with(id: String) -> Transaction {
        var t = self
        t.id = id
        return t
    }
}

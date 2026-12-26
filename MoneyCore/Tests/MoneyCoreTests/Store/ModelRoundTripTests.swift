import Foundation
import Testing
@testable import MoneyCore

@Suite("Model <-> domain round trips")
struct ModelRoundTripTests {
    @Test func item() { #expect(ItemModel(from: StoreFx.item).domain == StoreFx.item) }
    @Test func account() { #expect(AccountModel(from: StoreFx.account).domain == StoreFx.account) }

    @Test func transaction() {
        var t = StoreFx.txn("t1")
        t.categoryID = .dining; t.categorySource = .user; t.userCategoryID = .dining
        t.transferPairID = "t2"; t.possibleDuplicate = true; t.note = "n"; t.pendingTransactionID = "p1"
        #expect(TxnModel(from: t).domain == t)
    }

    @Test func category() {
        for c in Category.seed { #expect(CategoryModel(from: c).domain == c) }
    }

    @Test func merchantMap() {
        let m = MerchantMapping(normalizedMerchant: "cafe", categoryID: .dining, source: .model, confidence: .medium,
                                updatedAt: Date(timeIntervalSince1970: 5))
        #expect(MerchantMapModel(from: m).domain == m)
    }

    @Test func rule() {
        let r = Rule(matchKind: .amountRange, matchValue: "100...200", categoryID: .gifts, priority: 3)
        #expect(RuleModel(from: r).domain == r)
    }

    @Test func recurring() {
        let s = RecurringStream(id: "s1", accountID: "acc1", merchant: "Netflix", cadence: .monthly, typicalCents: 1599,
                                lastDay: DayKey(2026, 2, 1), nextDay: DayKey(2026, 3, 1), categoryID: .entertainment,
                                isSubscription: true, isActive: true, source: .plaid, direction: .outflow, amountVaries: true)
        let m = RecurringStreamModel(from: s, itemID: "item1")
        #expect(m.domain == s)
        #expect(m.itemID == "item1")
    }

    @Test func liabilityKeepsDecimalAPR() {
        let l = Liability(accountID: "acc1", aprPercent: Decimal(string: "24.99"), statementCents: 5000,
                          statementDay: DayKey(2026, 1, 5), minPaymentCents: 35, dueDay: DayKey(2026, 1, 28),
                          lastPaymentCents: 100, lastPaymentDay: DayKey(2025, 12, 28))
        #expect(LiabilityModel(from: l).domain == l)
    }

    @Test func securityHoldingInvTxn() {
        let s = Security(id: "sec1", ticker: "VTI", name: "Vanguard Total", type: "etf")
        #expect(SecurityModel(from: s).domain == s)
        let h = Holding(accountID: "acc1", securityID: "sec1", quantity: Decimal(string: "12.345678")!,
                        price: Decimal(string: "250.123")!, priceAsOf: DayKey(2026, 3, 1), valueCents: 308_800, costBasisCents: 250_000)
        #expect(HoldingModel(from: h).domain == h)
        let t = InvestmentTxn(id: "i1", accountID: "acc1", securityID: "sec1", day: DayKey(2026, 3, 2), type: "buy", subtype: "buy",
                              quantity: Decimal(string: "0.5")!, price: Decimal(string: "250.1")!, amountCents: 12_505, feesCents: 0)
        #expect(InvTxnModel(from: t).domain == t)
        var partHolding = h, partTxn = t
        partHolding.incomplete = true
        partTxn.incomplete = true
        #expect(HoldingModel(from: partHolding).domain == partHolding)
        #expect(InvTxnModel(from: partTxn).domain == partTxn)
    }

    @Test func snapshotNetWorthManualHistory() {
        let s = BalanceSnapshot(accountID: "acc1", day: DayKey(2026, 1, 1), balanceCents: -5, source: .rebuilt)
        #expect(BalanceSnapshotModel(from: s).domain == s)
        let n = NetWorthDay(day: DayKey(2026, 1, 1), totalCents: 10, cashCents: 4, investmentsCents: 6,
                            investmentsSource: .carried, approximate: true)
        #expect(NetWorthDayModel(from: n).domain == n)
        let m = ManualAsset(name: "Car", valueCents: 900_000, includeInNetWorth: false, updatedAt: Date(timeIntervalSince1970: 9))
        #expect(ManualAssetModel(from: m).domain == m)
        let h = HistoryCheckResult(accountID: "acc1", day: DayKey(2026, 1, 1), knownCents: 5, rebuiltCents: 7,
                                   anchorSource: .statement, checkedAt: Date(timeIntervalSince1970: 3))
        #expect(HistoryCheckModel(from: h).domain == h)
    }

    @Test func budget() {
        let b = BudgetPlan(month: MonthKey(year: 2026, month: 3), lines: [.dining: 30_000, .groceries: 50_000],
                           notes: [.dining: "less"], savingsGoalCents: 10_000, createdBy: .builder)
        #expect(BudgetMonthModel(from: b).domain == b)
    }
}

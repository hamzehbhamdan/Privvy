import Testing
import Foundation
@testable import MoneyCore

@Suite struct TransferMatcherTests {
    let d = DayKey(2026, 4, 10)

    @Test func pairsEqualAndOppositeAcrossAccounts() {
        let out = Fx.txn("a", d, 50_000, account: "chk", category: .transfer)
        let inn = Fx.txn("b", d.adding(days: 1), -50_000, account: "sav", category: .transfer)
        let r = TransferMatcher.match([out, inn])
        #expect(r["a"] == "pair:a|b" && r["b"] == "pair:a|b")
    }

    @Test func pairIDIsOrderIndependent() {
        let out = Fx.txn("z", d, 50_000, account: "chk", category: .transfer)
        let inn = Fx.txn("b", d, -50_000, account: "sav", category: .transfer)
        #expect(TransferMatcher.match([out, inn])["z"] == "pair:b|z")
        #expect(TransferMatcher.match([inn, out])["z"] == "pair:b|z")
    }

    @Test func threeDaysMatchesFourDoesNot() {
        let out = Fx.txn("a", d, 10_000, account: "chk", category: .transfer)
        let three = Fx.txn("b", d.adding(days: 3), -10_000, account: "sav", category: .transfer)
        let four = Fx.txn("c", d.adding(days: 4), -10_000, account: "sav", category: .transfer)
        #expect(TransferMatcher.match([out, three]).count == 2)
        #expect(TransferMatcher.match([out, four]).isEmpty)
        #expect(TransferMatcher.match([out, three.withDay(d.adding(days: -3))]).count == 2)   // earlier works too
    }

    @Test func sameAccountNeverPairs() {
        let out = Fx.txn("a", d, 10_000, account: "chk", category: .transfer)
        let inn = Fx.txn("b", d, -10_000, account: "chk", category: .transfer)
        #expect(TransferMatcher.match([out, inn]).isEmpty)
    }

    @Test func coffeeAndRefundAreNotPaired() {
        let coffee = Fx.txn("a", d, 1_000, account: "chk", category: .dining)
        let refund = Fx.txn("b", d, -1_000, account: "card", category: .dining)
        #expect(TransferMatcher.match([coffee, refund]).isEmpty)
    }

    @Test func pfcPrimaryQualifiesWithoutCategory() {
        let out = Fx.txn("a", d, 2_000, account: "chk", primary: "TRANSFER_OUT")
        let inn = Fx.txn("b", d, -2_000, account: "card", primary: "LOAN_PAYMENTS")
        #expect(TransferMatcher.match([out, inn]).count == 2)
    }

    @Test func pendingRowsAreSkipped() {
        let out = Fx.txn("a", d, 2_000, account: "chk", category: .transfer, pending: true)
        let inn = Fx.txn("b", d, -2_000, account: "sav", category: .transfer)
        #expect(TransferMatcher.match([out, inn]).isEmpty)
    }

    @Test func noDoublePairingAndClosestGapWins() {
        // One outflow, two candidate inflows: the same-day one wins, the other stays unpaired.
        let out = Fx.txn("a", d, 7_500, account: "chk", category: .transfer)
        let near = Fx.txn("b", d, -7_500, account: "sav", category: .transfer)
        let far = Fx.txn("c", d.adding(days: 2), -7_500, account: "card", category: .transfer)
        let r = TransferMatcher.match([out, far, near])
        #expect(r.keys.sorted() == ["a", "b"])
        #expect(r["c"] == nil)
    }

    @Test func twoIdenticalTransfersPairOneToOne() {
        let o1 = Fx.txn("o1", d, 5_000, account: "chk", category: .transfer)
        let o2 = Fx.txn("o2", d.adding(days: 2), 5_000, account: "chk", category: .transfer)
        let i1 = Fx.txn("i1", d, -5_000, account: "sav", category: .transfer)
        let i2 = Fx.txn("i2", d.adding(days: 2), -5_000, account: "sav", category: .transfer)
        let r = TransferMatcher.match([o1, o2, i1, i2])
        #expect(r["o1"] == "pair:i1|o1")
        #expect(r["o2"] == "pair:i2|o2")
        #expect(Set(r.values).count == 2)
    }

    @Test func excludedAccountsDoNotTakePart() {
        var sav = Fx.savings
        sav.includeInNetWorth = false
        let out = Fx.txn("a", d, 5_000, account: "chk", category: .transfer)
        let inn = Fx.txn("b", d, -5_000, account: "sav", category: .transfer)
        #expect(TransferMatcher.match([out, inn], accounts: [Fx.checking, sav]).isEmpty)
        #expect(TransferMatcher.match([out, inn], accounts: [Fx.checking, Fx.savings]).count == 2)
    }

    @Test func masksAreIgnored() {
        var a = Fx.checking; a.mask = "1111"
        var b = Fx.savings; b.mask = "9999"
        let out = Fx.txn("a", d, 5_000, account: "chk", name: "Transfer to 1234", category: .transfer)
        let inn = Fx.txn("b", d, -5_000, account: "sav", name: "Transfer from 0000", category: .transfer)
        #expect(TransferMatcher.match([out, inn], accounts: [a, b]).count == 2)
    }

    @Test func pairedSetFeedsClassifier() {
        let out = Fx.txn("a", d, 5_000, account: "chk", category: .transfer)
        let inn = Fx.txn("b", d, -5_000, account: "sav", category: .transfer)
        let pairs = TransferMatcher.match([out, inn])
        let paired = [out, inn].map { t -> Transaction in var c = t; c.transferPairID = pairs[t.id]; return c }
        let s = SpendingSummary(transactions: paired, accounts: Fx.accounts, categories: Category.seed)
        #expect(s.rows.allSatisfy { $0.flow == .internalTransfer })
    }
}

private extension Transaction {
    func withDay(_ day: DayKey) -> Transaction { var c = self; c.day = day; return c }
}

@Suite struct DuplicateDetectorTests {
    let d = DayKey(2026, 4, 10)

    @Test func flagsPendingTwinsOnly() {
        let a = Fx.txn("a", d, 1_299, name: "SQ *Pizza Place #1", pending: true)
        let b = Fx.txn("b", d, 1_299, name: "Pizza Place", pending: true)
        let c = Fx.txn("c", d, 1_299, name: "Pizza Place", pending: false)
        #expect(DuplicateDetector.possibleDuplicates([a, b, c]) == ["a", "b"])
    }

    @Test func differentAmountOrDayOrMerchantAreNotDuplicates() {
        let base = Fx.txn("a", d, 1_000, name: "Cafe", pending: true)
        #expect(DuplicateDetector.possibleDuplicates([base, Fx.txn("b", d, 1_001, name: "Cafe", pending: true)]).isEmpty)
        #expect(DuplicateDetector.possibleDuplicates([base, Fx.txn("b", d.adding(days: 1), 1_000, name: "Cafe", pending: true)]).isEmpty)
        #expect(DuplicateDetector.possibleDuplicates([base, Fx.txn("b", d, 1_000, name: "Bakery", pending: true)]).isEmpty)
    }

    @Test func threeWayGroupFlagsAll() {
        let rows = (1...3).map { Fx.txn("p\($0)", d, 500, name: "Cafe", pending: true) }
        #expect(DuplicateDetector.possibleDuplicates(rows).count == 3)
    }
}

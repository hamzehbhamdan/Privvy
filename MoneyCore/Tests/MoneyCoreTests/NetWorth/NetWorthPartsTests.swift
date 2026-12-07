import Foundation
import Testing
@testable import MoneyCore

struct NetWorthPartsTests {
    typealias F = NWFixture

    static func account(_ id: String, _ kind: AccountKind, _ cents: Cents?, subtype: String? = nil, mask: String? = nil,
                        include: Bool = true, item: String = "bank") -> Account {
        var a = Account(id: id, itemID: item, name: id.capitalized, kind: kind, currentCents: cents, includeInNetWorth: include)
        a.subtype = subtype
        a.mask = mask
        return a
    }

    static let accounts = [
        account("checking", .depository, 820_000, subtype: "checking", mask: "6604"),
        account("savings", .depository, 2_000_000, subtype: "savings"),
        account("brokerage", .investment, 6_650_000, item: "broker"),
        account("visa", .credit, 180_000, mask: "1111"),
        account("amex", .credit, 40_000),
        account("car", .loan, 1_200_000),
        account("old", .depository, 99_999, include: false),
    ]

    static func insights(_ accounts: [Account] = accounts, manual: [ManualAsset] = [], txns: [Transaction] = []) -> Insights {
        let items = [Item(id: "bank", institutionName: "Harbor Bank"), Item(id: "broker", institutionName: "Summit Invest")]
        return Insights(ledger: Ledger(items: items, accounts: accounts, transactions: txns, manualAssets: manual),
                        netWorthDays: [], today: F.today)
    }

    @Test func groupsAccountsUnderAssetsAndDebts() {
        let p = NetWorthParts.build(Self.insights())
        #expect(p.assets.map(\.kind) == [.cash, .savings, .investments])
        #expect(p.debts.map(\.kind) == [.cards, .loans])
        #expect(p.assetsCents == 820_000 + 2_000_000 + 6_650_000)
        #expect(p.debtsCents == 180_000 + 40_000 + 1_200_000)
        // Largest first within a group.
        #expect(p.debts[0].lines.map(\.id) == ["visa", "amex"])
        #expect(p.assets[0].lines[0].detail == "Harbor Bank ••6604")
        #expect(p.assets[2].lines[0].detail == "Summit Invest")
        // Accounts left out of net worth are left out here too.
        #expect(!p.assets.flatMap(\.lines).contains { $0.id == "old" })
    }

    @Test func linesAlwaysAddUpToTheHeadline() {
        let manual = [ManualAsset(name: "Car", valueCents: 1_500_000, updatedAt: Date(timeIntervalSince1970: 0)),
                      ManualAsset(name: "Hidden", valueCents: 9_000, includeInNetWorth: false, updatedAt: Date(timeIntervalSince1970: 0))]
        let overdrawn = Self.account("joint", .depository, -5_000)
        let credit = Self.account("store", .credit, -2_500)
        let ins = Self.insights(Self.accounts + [overdrawn, credit], manual: manual)
        let p = NetWorthParts.build(ins)
        #expect(p.totalCents == ins.netWorthCents)
        #expect(p.assets.last?.kind == .otherAssets)
        #expect(p.assets.last?.lines.map(\.name) == ["Car"])
        #expect(p.debts[0].lines.last?.cents == -2_500)
    }

    @Test func moneyOnItsWayIsNotEstimated() {
        // A card payment left checking yesterday; the card hasn't shown it yet. The total is the balances as reported.
        let out = Transaction(id: "pay", accountID: "checking", day: F.today.adding(days: -1), amountCents: 50_000,
                              name: "Payment to Visa", categoryID: .cardPayment)
        let ins = Self.insights(txns: [out])
        let p = NetWorthParts.build(ins)
        #expect(p.totalCents == p.assetsCents - p.debtsCents)
        #expect(p.totalCents == ins.netWorthCents)
    }

    @Test func detailSkipsTheBankWhenTheAccountIsNamedAfterIt() {
        var card = Self.account("card", .credit, 10_000, mask: "1177")
        card.name = "Harbor Bank Rewards"
        let p = NetWorthParts.build(Self.insights([card]))
        #expect(p.debts[0].lines[0].detail == "••1177")
    }

    @Test func emptyLedgerHasNoGroups() {
        let p = NetWorthParts.build(Self.insights([]))
        #expect(p.assets.isEmpty && p.debts.isEmpty && p.totalCents == 0)
    }
}

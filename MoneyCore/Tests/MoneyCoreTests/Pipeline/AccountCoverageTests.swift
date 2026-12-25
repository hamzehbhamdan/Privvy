import Foundation
import Testing
@testable import MoneyCore

@Suite struct AccountCoverageTests {
    let today = DayKey(2026, 12, 7)

    @Test func countsAndDatesPerAccount() {
        let chk = Account(id: "chk", itemID: "i", name: "Checking", kind: .depository, currentCents: 1_000)
        let card = Account(id: "card", itemID: "i", name: "Card", kind: .credit, currentCents: 500)
        let brk = Account(id: "brk", itemID: "j", name: "Brokerage", kind: .investment)
        func txn(_ id: String, _ account: String, _ back: Int, pending: Bool = false) -> Transaction {
            Transaction(id: id, accountID: account, day: today.adding(days: -back), amountCents: 100, name: id, pending: pending)
        }
        let ledger = Ledger(
            accounts: [chk, card, brk],
            transactions: [txn("a", "chk", 400), txn("b", "chk", 3), txn("c", "chk", 0, pending: true), txn("d", "card", 30)],
            liabilities: [Liability(accountID: "card", statementCents: 20_000, statementDay: today.adding(days: -12))],
            holdings: [Holding(accountID: "brk", securityID: "vti", quantity: 1, price: 1, valueCents: 100)],
            investmentTxns: [InvestmentTxn(id: "x", accountID: "brk", day: today.adding(days: -200), type: "buy",
                                           quantity: 1, price: 1, amountCents: 100)],
            snapshots: [BalanceSnapshot(accountID: "chk", day: today.adding(days: -10), balanceCents: 1, source: .live),
                        BalanceSnapshot(accountID: "chk", day: today, balanceCents: 1, source: .live),
                        BalanceSnapshot(accountID: "chk", day: today.adding(days: -5), balanceCents: 1, source: .rebuilt),
                        BalanceSnapshot(accountID: "brk", day: today.adding(days: -300), balanceCents: 1, source: .statement)])
        let c = AccountCoverage.build(ledger, today: today)
        #expect(c["chk"]?.transactions == 3 && c["chk"]?.pending == 1)
        #expect(c["chk"]?.firstDay == today.adding(days: -400) && c["chk"]?.lastDay == today)
        #expect(c["chk"]?.readings == 2 && c["chk"]?.firstReading == today.adding(days: -10))
        #expect(c["chk"]?.historyFrom == today.adding(days: -400))
        #expect(c["card"]?.statements == 1 && c["card"]?.historyFrom == today.adding(days: -30))
        #expect(c["brk"]?.investmentTxns == 1 && c["brk"]?.holdings == 1 && c["brk"]?.statements == 1)
        #expect(c["brk"]?.historyFrom == today.adding(days: -300))
    }
}

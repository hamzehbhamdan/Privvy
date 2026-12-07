import Foundation
@testable import MoneyCore

/// Small synthetic ledgers for the recap and alert tests.
enum NotifyFixtures {
    static let today = DayKey(2026, 12, 7)          // a Monday
    static let weekEnd = DayKey(2026, 12, 6)        // the Sunday before

    static let account = Account(id: "card", itemID: "item", name: "Sapphire Card", mask: "4242", kind: .credit)

    static func charge(_ id: String, _ day: DayKey, _ cents: Cents, _ merchant: String, category: CategoryID = .shopping,
                       pending: Bool = false, pendingID: String? = nil, account: String = "card") -> Transaction {
        Transaction(id: id, accountID: account, day: day, amountCents: cents, name: merchant.uppercased(),
                    merchantName: merchant, pending: pending, pendingTransactionID: pendingID, categoryID: category)
    }

    static func insights(_ txns: [Transaction], streams: [RecurringStream] = [], accounts: [Account] = [account],
                         netWorth: [NetWorthDay] = [], today: DayKey = today) -> Insights {
        Insights(ledger: Ledger(accounts: accounts, transactions: txns, recurring: streams), netWorthDays: netWorth, today: today)
    }

    static func stream(_ merchant: String, cadence: Cadence = .monthly, cents: Cents, last: DayKey,
                       next: DayKey? = nil, varies: Bool = false) -> RecurringStream {
        RecurringStream(id: "plaid:\(merchant)", accountID: "card", merchant: merchant, cadence: cadence, typicalCents: cents,
                        lastDay: last, nextDay: next ?? last.addingMonths(1), isSubscription: true, source: .plaid,
                        amountVaries: varies)
    }

    static func netWorth(_ day: DayKey, _ cents: Cents) -> NetWorthDay {
        NetWorthDay(day: day, totalCents: cents, cashCents: cents, investmentsCents: nil, investmentsSource: .none)
    }
}

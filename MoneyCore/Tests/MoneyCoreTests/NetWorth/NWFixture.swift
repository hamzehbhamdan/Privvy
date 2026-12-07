import Foundation
@testable import MoneyCore

/// Synthetic fixtures shared by the net worth tests.
enum NWFixture {
    static let today = DayKey(2026, 12, 6)

    static func account(_ id: String, _ kind: AccountKind = .depository, current: Cents?,
                        pending: PendingInclusion = .no, include: Bool = true,
                        status: HistoryStatus = .unchecked, reliableFrom: DayKey? = nil) -> Account {
        Account(id: id, itemID: "item", name: id, kind: kind, currentCents: current,
                includeInNetWorth: include, currentIncludesPending: pending,
                historyStatus: status, historyReliableFrom: reliableFrom)
    }

    static func txn(_ id: String, _ account: String, _ day: DayKey, _ amount: Cents,
                    pending: Bool = false, pair: String? = nil) -> Transaction {
        Transaction(id: id, accountID: account, day: day, amountCents: amount, name: id,
                    pending: pending, transferPairID: pair)
    }

    static func snap(_ account: String, _ day: DayKey, _ cents: Cents,
                     _ source: SnapshotSource = .live) -> BalanceSnapshot {
        BalanceSnapshot(accountID: account, day: day, balanceCents: cents, source: source)
    }
}

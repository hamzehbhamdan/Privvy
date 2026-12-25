import Foundation

/// How far back each bank or card account's balance is known. The chart (`NetWorthSeries.build`), the reason under it
/// (`historyGaps`) and Settings → Account history all go by these days.
public enum HistoryCoverage {
    /// A linked bank shares at least this many days before the link. It's what Plaid asks for by default, and the
    /// shortest limit its documentation names for a bank.
    public static let sharedDays = 90
    /// This many posted transactions in the `busyWindow` days from an account's first one make it a busy account.
    static let busyRows = 10
    static let busyWindow = 30
    /// Plaid's subtypes for accounts whose balance can move without a transaction: interest accrues, a fund is revalued.
    static let movesOnItsOwn: Set<String> = ["cd", "hsa"]

    /// accountID → first day its balance is known; no entry for an account without posted transactions or a balance.
    ///
    /// The balance is walked back through posted transactions, so it's known from the first one. A checking, savings or
    /// card account is often quiet for months before that, and its balance simply didn't move: once its bank has sent
    /// all its history, its quiet days count back to `sharedDays` before its first live reading, which the sync that
    /// linked it saved. Balances saved on those days are checked like any other (`HistoryRebuild.rebuild`).
    ///
    /// Some accounts keep the first-transaction rule: a busy one, whose history starting all at once looks cut off by
    /// the bank; an imported one, whose file says nothing about earlier days; and a loan, CD or HSA, whose balance
    /// moves without transactions.
    public static func starts(accounts: [Account], items: [Item], transactions: [Transaction], snapshots: [BalanceSnapshot],
                              today: DayKey) -> [String: DayKey] {
        let banks = accounts.filter { ($0.kind == .depository || $0.kind.isLiability) && $0.currentCents != nil }
        let complete = Set(items.filter { $0.historyComplete && !Item.isImported($0.id) }.map(\.id))
        let ids = Set(banks.map(\.id))
        var posted: [String: [DayKey]] = [:]
        for t in transactions where !t.pending && t.day <= today && ids.contains(t.accountID) {
            posted[t.accountID, default: []].append(t.day)
        }
        var firstReading: [String: DayKey] = [:]
        for s in snapshots where s.source == .live && ids.contains(s.accountID) {
            firstReading[s.accountID] = min(firstReading[s.accountID] ?? s.day, s.day)
        }
        var out: [String: DayKey] = [:]
        for a in banks {
            guard let days = posted[a.id], let first = days.min() else { continue }
            out[a.id] = first
            guard a.kind != .loan, !movesOnItsOwn.contains(a.subtype?.lowercased() ?? ""),
                  complete.contains(a.itemID), let reading = firstReading[a.id],
                  days.count(where: { $0 < first.adding(days: busyWindow) }) < busyRows else { continue }
            out[a.id] = min(first, reading.adding(days: -sharedDays))
        }
        return out
    }
}

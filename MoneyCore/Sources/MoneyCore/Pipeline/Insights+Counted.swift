import Foundation

extension Insights {
    /// Accounts whose transactions stay out of every list and total: hidden ones and ones turned off in Accounts.
    public var uncountedAccountIDs: Set<String> {
        Set(ledger.accounts.filter { $0.isHidden || !$0.includeInNetWorth }.map(\.id))
    }

    /// `rows` without those from hidden or uncounted accounts. Lists, search and totals use this so they agree
    /// with Home and with the account filter, which don't offer those accounts. Order is kept.
    public func counted(_ rows: [ClassifiedTransaction]) -> [ClassifiedTransaction] {
        let skip = uncountedAccountIDs
        return skip.isEmpty ? rows : rows.filter { !skip.contains($0.txn.accountID) }
    }

    /// Every transaction from a visible, counted account.
    public var countedRows: [ClassifiedTransaction] { counted(summary.rows) }

    /// The newest `limit` transactions from visible, counted accounts, newest first (same day: higher id first).
    /// Rows are stored newest day first, so only the first few are looked at.
    public func latestCounted(_ limit: Int) -> [ClassifiedTransaction] {
        let skip = uncountedAccountIDs
        var picked: [ClassifiedTransaction] = []
        for row in summary.rows where !skip.contains(row.txn.accountID) {
            // Keep going through the day of the last pick: its rows are in id order, and the newest id comes first.
            if picked.count >= limit, let last = picked.last, row.txn.day < last.txn.day { break }
            picked.append(row)
        }
        return Array(picked.sorted { ($0.txn.day, $0.txn.id) > ($1.txn.day, $1.txn.id) }.prefix(limit))
    }
}

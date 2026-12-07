import MoneyCore
import SwiftUI

/// Remembers the last result of an expensive calculation in a view's `body`, so it reruns only when its key changes
/// (not on every keystroke, tap or scroll). Keep it in `@State`. It is a class on purpose: filling it while `body`
/// runs doesn't ask SwiftUI to redraw.
final class Memo<Key: Equatable, Value> {
    private var key: Key?
    private var value: Value?

    func get(_ key: Key, _ make: () -> Value) -> Value {
        if let value, self.key == key { return value }
        let fresh = make()
        self.key = key
        self.value = fresh
        return fresh
    }
}

/// Tells one `Insights` from the next without comparing their contents. `AppModel` builds a fresh `Insights`
/// whenever anything changes, so a new rows buffer means new data. (The previous one is still alive while the
/// new one is built, so two neighbouring ones never share an address.)
struct InsightsStamp: Hashable {
    let rows: UInt
    let count: Int
    let today: DayKey

    init(_ insights: Insights) {
        rows = insights.summary.rows.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
        count = insights.summary.rows.count
        today = insights.today
    }
}

extension Insights {
    var stamp: InsightsStamp { InsightsStamp(self) }

    /// Accounts whose transactions stay out of every list and total: hidden ones and ones turned off in Accounts.
    var uncountedAccountIDs: Set<String> {
        Set(ledger.accounts.filter { $0.isHidden || !$0.includeInNetWorth }.map(\.id))
    }

    /// `rows` without those from hidden or uncounted accounts. Lists, search and totals use this so they agree
    /// with Home and with the account filter, which don't offer those accounts. Order is kept.
    func counted(_ rows: [ClassifiedTransaction]) -> [ClassifiedTransaction] {
        let skip = uncountedAccountIDs
        return skip.isEmpty ? rows : rows.filter { !skip.contains($0.txn.accountID) }
    }

    /// Every transaction from a visible, counted account.
    var countedRows: [ClassifiedTransaction] { counted(summary.rows) }

    /// The newest `limit` transactions from visible, counted accounts, newest first (same day: higher id first).
    /// Rows are stored newest day first, so only the first few are looked at.
    func latestCounted(_ limit: Int) -> [ClassifiedTransaction] {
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

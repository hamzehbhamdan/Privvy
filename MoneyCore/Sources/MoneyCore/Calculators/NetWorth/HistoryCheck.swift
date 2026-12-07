import Foundation

/// Result of checking one account's rebuilt history against its anchors (spec 7.6c).
public struct HistoryCheckOutcome: Sendable, Equatable {
    public var results: [HistoryCheckResult]
    public var status: HistoryStatus
    /// For `.drift`: the day after the latest failing anchor. Earlier days are drawn dashed.
    public var reliableFrom: DayKey?
    /// Largest absolute difference across anchors, in cents.
    public var largestDiff: Cents
}

/// Compares a rebuilt history with independently known balances.
public enum HistoryCheck {
    /// Anchors within this many cents (inclusive) count as matching.
    public static let toleranceCents: Cents = 100
    /// An anchor must be at least this many days old for the account to count as checked.
    public static let minimumAnchorAgeDays = 7
    /// A card statement covers activity through its closing date, which can be a few days before the date the
    /// statement carries (some issuers date it the day after closing, before that day's charges).
    public static let statementSlackDays = 3

    /// The rebuilt balance to compare with an anchor: the end of the anchor's day, or for a statement whichever of
    /// its day and the `statementSlackDays` before it comes closest. Nil when none of those days is rebuilt.
    public static func rebuilt(for anchor: BalanceSnapshot, in balances: [DayKey: Cents]) -> Cents? {
        guard anchor.source == .statement else { return balances[anchor.day] }
        let candidates = (0...statementSlackDays).compactMap { balances[anchor.day.adding(days: -$0)] }
        return candidates.min { abs($0 - anchor.balanceCents) < abs($1 - anchor.balanceCents) }
    }

    /// Evaluates `history` against `anchors`. Only this account's `.live`, `.assets` and `.statement` anchors dated
    /// before `today` and inside the history's coverage are used (statements per `rebuilt(for:in:)`). Drift wins over insufficient: any anchor off by
    /// more than $1.00 is drift; otherwise no anchor at least 7 days old is insufficient; otherwise verified.
    public static func evaluate(account: Account, history: AccountHistory, anchors: [BalanceSnapshot],
                                today: DayKey, checkedAt: Date) -> HistoryCheckOutcome {
        let allowed: Set<SnapshotSource> = [.live, .assets, .statement]
        let usable = anchors
            .filter { $0.accountID == account.id && allowed.contains($0.source) && $0.day < today }
            .compactMap { a in rebuilt(for: a, in: history.balances).map { (anchor: a, rebuilt: $0) } }
            .sorted { $0.anchor.day < $1.anchor.day }
        let results = usable.map {
            HistoryCheckResult(accountID: account.id, day: $0.anchor.day, knownCents: $0.anchor.balanceCents,
                               rebuiltCents: $0.rebuilt, anchorSource: $0.anchor.source, checkedAt: checkedAt)
        }
        let largest = results.map { abs($0.diffCents) }.max() ?? 0
        let failing = results.filter { abs($0.diffCents) > toleranceCents }
        if let latestFail = failing.map(\.day).max() {
            return HistoryCheckOutcome(results: results, status: .drift, reliableFrom: latestFail.adding(days: 1),
                                       largestDiff: largest)
        }
        let hasOldAnchor = results.contains { today.days(since: $0.day) >= minimumAnchorAgeDays }
        return HistoryCheckOutcome(results: results, status: hasOldAnchor ? .verified : .insufficient,
                                   reliableFrom: nil, largestDiff: largest)
    }

    /// A card's last statement balance and date as a `.statement` anchor, or nil when either is missing.
    public static func statementAnchor(for liability: Liability) -> BalanceSnapshot? {
        guard let cents = liability.statementCents, let day = liability.statementDay else { return nil }
        return BalanceSnapshot(accountID: liability.accountID, day: day, balanceCents: cents, source: .statement)
    }
}

import Foundation

/// Result of checking one account's rebuilt history against its anchors (spec 7.6c).
public struct HistoryCheckOutcome: Sendable, Equatable {
    public var results: [HistoryCheckResult]
    public var status: HistoryStatus
    /// For `.drift`: the first day after the latest uncertain stretch (`HistoryCheck.stretches`).
    public var reliableFrom: DayKey?
    /// Largest absolute difference across anchors, in cents.
    public var largestDiff: Cents
}

/// Days whose rebuilt balance may be wrong. `from` nil means every day up to `through`.
public struct HistoryStretch: Equatable, Sendable {
    public var from: DayKey?
    public var through: DayKey

    public init(from: DayKey?, through: DayKey) {
        self.from = from
        self.through = through
    }

    public func contains(_ day: DayKey) -> Bool { day <= through && from.map { day >= $0 } ?? true }
}

/// How one check result compares with the rebuilt history.
public enum HistoryFit: Sendable {
    case match
    /// Off, but the balances around it match, so every transaction is there and only a posting day differs.
    case timing
    case off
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
    /// A transaction can reach the balance this many days after the day it carries (posted late), or before it
    /// (counted while it was pending).
    public static let postingSlackDays = 3
    /// A miss between two matches at most this many days apart is timing (`fit`).
    public static let timingGapDays = 14
    /// Sync readings off by one same amount this often within `shiftWindow` readings in a row are `shifted`.
    public static let shiftMinimum = 6
    public static let shiftWindow = 10
    /// On a day with more rows than this, so many combinations are possible that one would match almost anything.
    private static let maxRowsCombined = 6

    /// The rebuilt balance to compare with an anchor, whichever of these comes closest. Nil when none is rebuilt.
    /// - Statement: the end of its day or of the `statementSlackDays` before it.
    /// - Sync reading: any point during its day, since a sync sees only what has posted by then, or the end of any
    ///   day within `postingSlackDays`.
    /// - Assets report: the end of its day.
    public static func rebuilt(for anchor: BalanceSnapshot, in history: AccountHistory) -> Cents? {
        func ends(_ offsets: ClosedRange<Int>) -> [Cents] {
            offsets.compactMap { history.balances[anchor.day.adding(days: $0)] }
        }
        var candidates: [Cents]
        switch anchor.source {
        case .statement:
            candidates = ends(-statementSlackDays...0)
        case .live:
            guard let end = history.balances[anchor.day] else { return nil }
            // The day's end without each combination of its rows: any of them can post after the sync.
            candidates = [end]
            let rows = history.changes[anchor.day] ?? []
            if rows.count <= maxRowsCombined {
                for change in rows { candidates += candidates.map { $0 - change } }
            }
            candidates += ends(-postingSlackDays...postingSlackDays)
        default:
            return history.balances[anchor.day]
        }
        return candidates.min { abs($0 - anchor.balanceCents) < abs($1 - anchor.balanceCents) }
    }

    /// Evaluates `history` against `anchors`. Only this account's `.live`, `.assets` and `.statement` anchors dated
    /// before `today` and inside the history's coverage are used (`rebuilt(for:in:)`), one per day as the store keeps
    /// them: a statement rather than a sync reading, else the later one. Drift wins over insufficient:
    /// any anchor off by more than $1.00 that isn't just timing (`fit`) is drift; otherwise no anchor at least 7 days
    /// old is insufficient; otherwise verified.
    public static func evaluate(account: Account, history: AccountHistory, anchors: [BalanceSnapshot],
                                today: DayKey, checkedAt: Date) -> HistoryCheckOutcome {
        let allowed: Set<SnapshotSource> = [.live, .assets, .statement]
        var byDay: [DayKey: (anchor: BalanceSnapshot, rebuilt: Cents)] = [:]
        for a in anchors where a.accountID == account.id && allowed.contains(a.source) && a.day < today {
            guard let cents = rebuilt(for: a, in: history) else { continue }
            if byDay[a.day]?.anchor.source == .statement, a.source != .statement { continue }
            byDay[a.day] = (a, cents)
        }
        var usable = byDay.values.sorted { $0.anchor.day < $1.anchor.day }
        // Readings a missing transaction explains better than posting delays are compared with their day's end only.
        let live = usable.indices.filter { usable[$0].anchor.source == .live }
        let ends = live.map { history.balances[usable[$0].anchor.day] ?? usable[$0].rebuilt }
        for i in shifted(zip(live, ends).map { i, end in
            (off: end - usable[i].anchor.balanceCents, explained: abs(usable[i].rebuilt - usable[i].anchor.balanceCents) <= toleranceCents)
        }) {
            usable[live[i]].rebuilt = ends[i]
        }
        let results = usable.map {
            HistoryCheckResult(accountID: account.id, day: $0.anchor.day, knownCents: $0.anchor.balanceCents,
                               rebuiltCents: $0.rebuilt, anchorSource: $0.anchor.source, checkedAt: checkedAt)
        }
        let largest = results.map { abs($0.diffCents) }.max() ?? 0
        if let latest = stretches(results, today: today).last {
            return HistoryCheckOutcome(results: results, status: .drift, reliableFrom: latest.through.adding(days: 1),
                                       largestDiff: largest)
        }
        let hasOldAnchor = results.contains { today.days(since: $0.day) >= minimumAnchorAgeDays }
        return HistoryCheckOutcome(results: results, status: hasOldAnchor ? .verified : .insufficient,
                                   reliableFrom: nil, largestDiff: largest)
    }

    /// Indexes of the readings that a missing or extra transaction explains better than posting delays do. It leaves
    /// one same difference from the day's end on every earlier reading, while delays vary. Some of those readings can
    /// still fit once a nearby transaction of about that amount is left out (a paycheck like the missing one), so
    /// at least half of them must fit nothing nearby (`explained` false); purchases of one same price fit theirs.
    private static func shifted(_ readings: [(off: Cents, explained: Bool)]) -> Set<Int> {
        var found: Set<Int> = []
        for start in 0...max(0, readings.count - shiftWindow) {
            let window = start..<min(start + shiftWindow, readings.count)
            for i in window where abs(readings[i].off) > toleranceCents {
                let same = window.filter { abs(readings[$0].off - readings[i].off) <= toleranceCents }
                let unexplained = same.count { !readings[$0].explained }
                guard same.count >= shiftMinimum, unexplained * 2 >= same.count else { continue }
                found.formUnion(same[0]...same[same.count - 1])
            }
        }
        return found
    }

    /// Whether a result matches, and if not whether that can only be timing. `results` are all of one account's.
    ///
    /// A missing or extra transaction shifts every earlier balance, so when an earlier balance matches too, the
    /// transactions since then add up. If the matches on both sides are close together (today's balance, where the
    /// walk starts, always counts as one), the miss is only a transaction that posted on another day. That's for sync
    /// readings: a statement or a typed balance has its date's slack already, so one that's off is wrong.
    /// A sync reading older than every match has nothing before it to prove that. It's timing only if the next
    /// match comes as soon as a posting delay would clear.
    ///
    /// On an account with many transactions, some of them posted on other days, a small missing amount can pass for a
    /// delay on some readings, which leaves the days around those unmarked.
    public static func fit(_ r: HistoryCheckResult, among results: [HistoryCheckResult], today: DayKey) -> HistoryFit {
        if matches(r) { return .match }
        guard r.anchorSource == .live else { return .off }
        let (before, after) = matchingDays(around: r.day, in: results)
        if let before { return (after ?? today).days(since: before) <= timingGapDays ? .timing : .off }
        guard let after, let first = results.map(\.day).min() else { return .off }
        return after.days(since: first) <= postingSlackDays ? .timing : .off
    }

    /// The days that may be wrong, in order: around each result that is `.off`, back to the nearest match before it
    /// (every earlier day when there is none) and up to the nearest match after it (its own day when there is none).
    public static func stretches(_ results: [HistoryCheckResult], today: DayKey) -> [HistoryStretch] {
        var through: [DayKey?: DayKey] = [:]
        for r in results where fit(r, among: results, today: today) == .off {
            let (before, after) = matchingDays(around: r.day, in: results)
            let from = before?.adding(days: 1), last = after?.adding(days: -1) ?? r.day
            through[from] = max(through[from] ?? last, last)
        }
        return through.map { HistoryStretch(from: $0.key, through: $0.value) }.sorted { $0.through < $1.through }
    }

    /// `stretches` for an account as saved: none unless its status is drift, and every day before its
    /// `historyReliableFrom` when its results aren't there to say more.
    public static func stretches(for account: Account, checks: [HistoryCheckResult], today: DayKey) -> [HistoryStretch] {
        guard account.historyStatus == .drift else { return [] }
        let found = stretches(checks.filter { $0.accountID == account.id }, today: today)
        guard found.isEmpty, let from = account.historyReliableFrom else { return found }
        return [HistoryStretch(from: nil, through: from.adding(days: -1))]
    }

    private static func matches(_ r: HistoryCheckResult) -> Bool { abs(r.diffCents) <= toleranceCents }

    private static func matchingDays(around day: DayKey, in results: [HistoryCheckResult]) -> (before: DayKey?, after: DayKey?) {
        let days = results.filter(matches).map(\.day)
        return (days.filter { $0 < day }.max(), days.filter { $0 > day }.min())
    }

    /// A card's last statement balance and date as a `.statement` anchor, or nil when either is missing.
    public static func statementAnchor(for liability: Liability) -> BalanceSnapshot? {
        guard let cents = liability.statementCents, let day = liability.statementDay else { return nil }
        return BalanceSnapshot(accountID: liability.accountID, day: day, balanceCents: cents, source: .statement)
    }
}

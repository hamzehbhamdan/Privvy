import Foundation

/// Combined banks + cards + manual assets series for net worth (spec 7.5, 7.6a).
public enum CashSeries {
    /// Default look-back window in days.
    public static let defaultWindowDays = 730
    static let manualPrefix = "manual:"

    /// Daily cash net worth from the window start (today minus `windowDays`, or the earliest coverage if later)
    /// through today. Counted accounts are bank, card and loan accounts with `includeInNetWorth`.
    ///
    /// Walk: `NWcash(d-1) = NWcash(d) + Σ amount(d)` using Plaid signs; this is correct for both banks and
    /// cards because a card's owed balance subtracts from net worth. Both legs of an internal transfer (same
    /// non-nil `transferPairID`, every leg in a counted account) are moved to the earlier leg's day so posting
    /// gaps do not create spikes. Manual assets (`manual:<uuid>` snapshots) are a carried-forward step function
    /// that contributes nothing before its first snapshot; assets marked excluded in `manualAssets` are dropped.
    public static func build(accounts: [Account], transactions: [Transaction], manualAssets: [ManualAsset] = [],
                             manualSnapshots: [BalanceSnapshot] = [], today: DayKey,
                             windowDays: Int = defaultWindowDays,
                             pendingOverrides: [String: PendingInclusion] = [:],
                             categories: [Category] = Category.seed,
                             readings: [BalanceSnapshot] = []) -> [DayKey: Cents] {
        buildWithOpening(accounts: accounts, transactions: transactions, manualAssets: manualAssets,
                         manualSnapshots: manualSnapshots, today: today, windowDays: windowDays,
                         pendingOverrides: pendingOverrides, categories: categories, readings: readings).series
    }

    /// `build`, plus the cash value at the end of the day before the series starts: the balance before the first
    /// known row. Days before the series (older investment statements) carry this back.
    public static func buildWithOpening(accounts: [Account], transactions: [Transaction], manualAssets: [ManualAsset] = [],
                                        manualSnapshots: [BalanceSnapshot] = [], today: DayKey,
                                        windowDays: Int = defaultWindowDays,
                                        pendingOverrides: [String: PendingInclusion] = [:],
                                        categories: [Category] = Category.seed,
                                        readings: [BalanceSnapshot] = []) -> (series: [DayKey: Cents], opening: Cents) {
        let counted = accounts.filter {
            $0.includeInNetWorth && ($0.kind == .depository || $0.kind.isLiability) && $0.currentCents != nil
        }
        let countedIDs = Set(counted.map(\.id))

        var base: Cents = 0
        // Today's point shows what the banks report (`current`), even when that includes pending rows.
        // The walk back starts from the posted-only balance so earlier days use posted rows only.
        let reportedToday = counted.reduce(Cents(0)) { $0 + $1.netWorthCents }
        for a in counted {
            let start = HistoryRebuild.startBalance(account: a, transactions: transactions,
                                                    override: pendingOverrides[a.id]) ?? 0
            base += a.kind.isLiability ? -start : start
        }

        // Posted rows up to today, with internal transfer legs aligned to the earlier day.
        let posted = transactions.filter { !$0.pending && $0.day <= today }
        var legs: [String: [Transaction]] = [:]
        for t in posted { if let p = t.transferPairID { legs[p, default: []].append(t) } }
        var effectiveDay: [String: DayKey] = [:]
        for group in legs.values where group.count >= 2 && group.allSatisfy({ countedIDs.contains($0.accountID) }) {
            let earliest = group.map(\.day).min() ?? today
            for t in group { effectiveDay[t.id] = earliest }
        }
        var amountByDay: [DayKey: Cents] = [:]
        var firstCoverage: DayKey?
        for t in posted where countedIDs.contains(t.accountID) {
            amountByDay[effectiveDay[t.id] ?? t.day, default: 0] += t.amountCents
            firstCoverage = min(firstCoverage ?? t.day, t.day)
        }

        // Manual asset readings, sorted by day per asset (stable, so the last input wins on a shared day).
        let excluded = Set(manualAssets.filter { !$0.includeInNetWorth }.map(\.snapshotAccountID))
        var perAsset: [String: [BalanceSnapshot]] = [:]
        for s in manualSnapshots where s.accountID.hasPrefix(manualPrefix) && !excluded.contains(s.accountID) && s.day <= today {
            perAsset[s.accountID, default: []].append(s)
        }
        for key in perAsset.keys { perAsset[key]?.sort { $0.day < $1.day } }
        if let firstManual = perAsset.values.compactMap({ $0.first?.day }).min() {
            firstCoverage = min(firstCoverage ?? firstManual, firstManual)
        }

        let windowStart = max(today.adding(days: -windowDays), firstCoverage ?? today)

        // Account walk, newest to oldest.
        var out: [DayKey: Cents] = [:]
        var value = base
        var day = today
        while day >= windowStart {
            out[day] = day == today ? reportedToday : value
            value += amountByDay[day] ?? 0
            day = day.adding(days: -1)
        }

        // Money in transit between counted accounts (one leg landed, the other has not) is added back so it
        // never reads as a loss. Days outside the window are skipped.
        let pairs = Dictionary(transactions.compactMap { t in t.transferPairID.map { (t.id, $0) } },
                               uniquingKeysWith: { a, _ in a })
        for (d, c) in TransferTransit.adjustments(accounts: accounts, transactions: transactions, categories: categories,
                                                   pairs: pairs, today: today, pendingOverrides: pendingOverrides,
                                                   readings: readings, historyWindowDays: windowDays)
        where out[d] != nil { out[d, default: 0] += c }

        // Add the manual step functions, oldest to newest.
        if !perAsset.isEmpty {
            var next: [String: Int] = [:]
            var latest: [String: Cents] = [:]
            for d in DayRange(windowStart, today).days {
                var manual: Cents = 0
                for (id, series) in perAsset {
                    var i = next[id] ?? 0
                    while i < series.count, series[i].day <= d { latest[id] = series[i].balanceCents; i += 1 }
                    next[id] = i
                    manual += latest[id] ?? 0
                }
                out[d, default: 0] += manual
            }
        }
        // After the walk, `value` is the accounts' balance at the end of the day before `windowStart`.
        var openingManual: Cents = 0
        for series in perAsset.values {
            if let last = series.last(where: { $0.day < windowStart }) { openingManual += last.balanceCents }
        }
        return (out, value + openingManual)
    }
}

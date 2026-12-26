import Foundation

/// Range control on the Home net worth and Investments cards.
public enum NetWorthRange: String, CaseIterable, Sendable {
    case oneWeek, oneMonth, threeMonths, sixMonths, oneYear, all

    /// First day of the range (inclusive), or nil for `.all`.
    public func startDay(today: DayKey) -> DayKey? {
        switch self {
        case .oneWeek: today.adding(days: -7)
        case .oneMonth: today.addingMonths(-1)
        case .threeMonths: today.addingMonths(-3)
        case .sixMonths: today.addingMonths(-6)
        case .oneYear: today.addingMonths(-12)
        case .all: nil
        }
    }
}

/// Start, end, delta and extremes of net worth over a range.
public struct NetWorthChange: Hashable, Sendable {
    public var startDay: DayKey
    public var endDay: DayKey
    public var startCents: Cents
    public var endCents: Cents
    public var deltaCents: Cents
    public var minCents: Cents
    public var maxCents: Cents
    /// True when investments have no reading at the start of the range but do at the end. `deltaCents` then
    /// compares cash and debts only, so a newly tracked brokerage doesn't show up as growth.
    public var cashOnly: Bool = false
    /// First day with an investment reading inside the range, if investments start partway through.
    public var investmentsSince: DayKey? = nil
    /// Last day in the window whose investment value is rebuilt or estimated rather than read; nil if none.
    public var investmentsEstimatedUntil: DayKey? = nil
}

/// Combines the cash series with investment readings into `NetWorthDay`s (spec 7.5).
public enum NetWorthSeries {
    /// One `NetWorthDay` per day of `cash` (up to today).
    ///
    /// Investments: `.live` snapshots of counted investment accounts. A day with a reading is `.reading`, later days
    /// carry the last reading per account forward (`.carried`), and days before the first reading have no
    /// investment value (`.none`). Totals sum each account's latest reading.
    ///
    /// Backfill: for a counted account, days before its first `.live` reading (all days if it has none) take the
    /// backfilled value when present. The day's source is `.estimated` if any account is estimated, else `.reading`
    /// if any account has a reading that day, else `.rebuilt` if any account is rebuilt, else `.carried`.
    ///
    /// Approximate: a day is approximate when it is earlier than the latest of the counted bank and card accounts'
    /// `coverageStarts` (`HistoryCoverage.starts`; that account's earlier days are unknown), or inside one of a counted
    /// account's `uncertain` stretches (`HistoryCheck.stretches`).
    ///
    /// Days: every day of `cash`, plus earlier backfilled days (statements older than the bank history). Those
    /// earlier days carry `cashBefore` back (the cash value before the first known row; the first cash value when
    /// nil) and are approximate when there are counted bank or card accounts and no `coverageStarts` say otherwise.
    public static func build(cash: [DayKey: Cents], accounts: [Account], investmentSnapshots: [BalanceSnapshot],
                             coverageStarts: [String: DayKey] = [:],
                             uncertain: [String: [HistoryStretch]] = [:], backfill: [String: InvestmentBackfillResult] = [:],
                             cashBefore: Cents? = nil, investmentFlows: [String: [DayKey: Cents]] = [:],
                             unknownFlows: [String: Set<DayKey>] = [:], withoutFlowData: Set<String> = [],
                             today: DayKey) -> [NetWorthDay] {
        let counted = accounts.filter { $0.includeInNetWorth }
        let banks = counted.filter { $0.kind == .depository || $0.kind.isLiability }
        let investmentIDs = Set(counted.filter { $0.kind == .investment }.map(\.id))

        let coveredFrom = banks.compactMap { coverageStarts[$0.id] }.max()
        let stretches = banks.flatMap { uncertain[$0.id] ?? [] }

        var readings: [String: [BalanceSnapshot]] = [:]
        for s in investmentSnapshots where s.source == .live && investmentIDs.contains(s.accountID) && s.day <= today {
            readings[s.accountID, default: []].append(s)
        }
        for key in readings.keys { readings[key]?.sort { $0.day < $1.day } }

        var next: [String: Int] = [:]
        var latest: [String: Cents] = [:]
        var result: [NetWorthDay] = []
        let accountIDs = Set(readings.keys).union(backfill.keys.filter { investmentIDs.contains($0) })
        let cashDays = cash.keys.filter { $0 <= today }.sorted()
        let cashStart = cashDays.first ?? today
        let backfillStart = accountIDs.compactMap { backfill[$0]?.values.keys.min() }.min()
        var allDays = cashDays
        if let b = backfillStart, b < cashStart {
            allDays = DayRange(b, cashStart.adding(days: -1)).days + cashDays
        }
        let firstCash = cashBefore ?? cashDays.first.flatMap { cash[$0] } ?? 0
        var perAccount: [String: [InvestmentReturns.Point?]] = [:]
        for id in accountIDs { perAccount[id] = Array(repeating: nil, count: allDays.count) }
        for (dayIndex, day) in allDays.enumerated() {
            var sawToday = false
            var readToday: Set<String> = []
            for (id, series) in readings {
                var i = next[id] ?? 0
                while i < series.count, series[i].day <= day {
                    latest[id] = series[i].balanceCents
                    if series[i].day == day { sawToday = true; readToday.insert(id) }
                    i += 1
                }
                next[id] = i
            }
            var total: Cents = 0
            var any = false
            var anyEstimated = false
            var anyRebuilt = false
            for id in accountIDs {
                if let v = latest[id] {
                    total += v
                    any = true
                    perAccount[id]?[dayIndex] = .init(cents: v, observed: readToday.contains(id))
                } else if let b = backfill[id], let v = b.values[day] {
                    total += v
                    any = true
                    switch b.sources[day] {
                    case .rebuilt: anyRebuilt = true
                    case .carried: break
                    default: anyEstimated = true
                    }
                    perAccount[id]?[dayIndex] = .init(cents: v, observed: b.sources[day] != .carried)
                }
            }
            let beforeCash = day < cashStart
            let cashCents = beforeCash ? firstCash : (cash[day] ?? 0)
            let investments: Cents? = any ? total : nil
            let source: InvestmentsSource
            if !any { source = .none }
            else if anyEstimated { source = .estimated }
            else if sawToday { source = .reading }
            else if anyRebuilt { source = .rebuilt }
            else { source = .carried }
            result.append(NetWorthDay(day: day, totalCents: cashCents + (investments ?? 0), cashCents: cashCents,
                                      investmentsCents: investments, investmentsSource: source,
                                      approximate: (coveredFrom.map { day < $0 } ?? (beforeCash && !banks.isEmpty))
                                          || stretches.contains { $0.contains(day) }))
        }
        let growth = InvestmentReturns.growth(days: allDays, values: perAccount, flows: investmentFlows,
                                              unknownFlows: unknownFlows, withoutFlowData: withoutFlowData)
        for i in result.indices { result[i].investmentsGrowth = growth[i] }
        return result
    }

    /// Chart points for a range: 1W and 1M daily, 3M weekly (every 7th day counting back from the latest day),
    /// 6M / 1Y / All month-ends plus the latest day. Output is ascending.
    public static func downsample(_ days: [NetWorthDay], range: NetWorthRange, today: DayKey) -> [NetWorthDay] {
        let sorted = days.filter { $0.day <= today }.sorted { $0.day < $1.day }
        guard let last = sorted.last else { return [] }
        let inRange = sorted.filter { d in range.startDay(today: today).map { d.day >= $0 } ?? true }
        switch range {
        case .oneWeek, .oneMonth:
            return inRange
        case .threeMonths:
            return inRange.filter { last.day.days(since: $0.day) % 7 == 0 }
        case .sixMonths, .oneYear, .all:
            return inRange.filter { $0.day == last.day || $0.day == $0.day.monthKey.lastDay }
        }
    }

    /// Start, end, delta, min and max of total net worth over a range (uses every day, not the downsampled points).
    public static func change(_ days: [NetWorthDay], over range: NetWorthRange, today: DayKey) -> NetWorthChange? {
        let start = range.startDay(today: today)
        let window = days.filter { d in d.day <= today && (start.map { d.day >= $0 } ?? true) }
            .sorted { $0.day < $1.day }
        guard let first = window.first, let last = window.last else { return nil }
        let totals = window.map(\.totalCents)
        let startsUncovered = first.investmentsSource == .none
        let since = startsUncovered ? window.first { $0.investmentsSource != .none }?.day : nil
        let cashOnly = since != nil
        let estimatedUntil = window.last { $0.investmentsSource == .estimated || $0.investmentsSource == .rebuilt }?.day
        let delta = cashOnly ? last.cashCents - first.cashCents : last.totalCents - first.totalCents
        return NetWorthChange(startDay: first.day, endDay: last.day, startCents: first.totalCents,
                              endCents: last.totalCents, deltaCents: delta,
                              minCents: totals.min() ?? 0, maxCents: totals.max() ?? 0,
                              cashOnly: cashOnly, investmentsSince: since, investmentsEstimatedUntil: estimatedUntil)
    }
}

/// Why some net worth days are drawn dashed: the counted bank or card account that sets `NetWorthDay.approximate`.
public struct NetWorthHistoryGap: Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        /// The account's history starts on `before`, so its earlier balances are unknown.
        case historyStarts
        /// The account's rebuilt balances didn't match a balance it reported (a sync reading or a statement).
        case doesNotMatch
    }
    /// First day less certain; nil when every earlier day is.
    public var from: DayKey?
    /// First day drawn solid.
    public var before: DayKey
    public var accountID: String
    public var accountName: String
    public var reason: Reason
    /// There are more stretches like this one before it.
    public var andEarlier = false

    public var stretch: HistoryStretch { HistoryStretch(from: from, through: before.adding(days: -1)) }
}

/// Why some net worth days have an estimated investment value, drawn dashed: the counted account it belongs to.
public struct InvestmentHistoryGap: Equatable, Sendable {
    public var accountID: String
    public var accountName: String
    public var estimate: InvestmentEstimate

    public init(accountID: String, accountName: String, estimate: InvestmentEstimate) {
        self.accountID = accountID
        self.accountName = accountName
        self.estimate = estimate
    }

    /// Looking up its funds' prices might bring the ones missing.
    public var needsPrices: Bool { if case .noPrices = estimate.reason { true } else { false } }

    /// `pricesOn`: "Look up prices for my funds" is on.
    public func cause(pricesOn: Bool) -> String {
        switch estimate.reason {
        case .noHoldings: return "\(accountName) doesn't list its holdings"
        case .doesNotMatch: return "\(accountName) doesn't match a balance it reported"
        case .noPrices where !pricesOn: return "fund prices for \(accountName) aren't looked up (Settings)"
        case .noPrices(let funds):
            return "no usable \(funds.count > 1 ? "prices" : "price") for \(names(funds)) in \(accountName)"
        case .missingAmounts: return "\(accountName) left out some shares, amounts or fund names"
        case .mayHaveSplit(let funds):
            return "\(names(funds)) in \(accountName) may have split, so "
                + (funds.count > 1 ? "their earlier share counts are a guess" : "its earlier share count is a guess")
        }
    }

    private func names(_ funds: [String]) -> String {
        let first = funds.first ?? "a fund"
        return switch funds.count {
        case ...1: first
        case 2: "\(first) and \(funds[1])"
        default: "\(first) and \(funds.count - 1) other funds"
        }
    }
}

extension NetWorthSeries {
    /// What makes days less certain, by the same rule `build` uses for `approximate`: the boundary before which every
    /// day is (the latest of the counted bank and card accounts' history starts and open stretches), and ahead of it
    /// the latest stretch between two matches that ends after that boundary, if any (`andEarlier` when there are more).
    /// `coverageStarts`: `HistoryCoverage.starts`, as given to `build`.
    public static func historyGaps(accounts: [Account], coverageStarts: [String: DayKey], checks: [HistoryCheckResult],
                                   today: DayKey) -> [NetWorthHistoryGap] {
        let banks = accounts.filter { $0.includeInNetWorth && ($0.kind == .depository || $0.kind.isLiability) }
        var gaps: [NetWorthHistoryGap] = []
        for a in banks {
            if let first = coverageStarts[a.id] {
                gaps.append(.init(from: nil, before: first, accountID: a.id, accountName: a.name, reason: .historyStarts))
            }
            gaps += HistoryCheck.stretches(for: a, checks: checks, today: today).map {
                .init(from: $0.from, before: $0.through.adding(days: 1), accountID: a.id, accountName: a.name, reason: .doesNotMatch)
            }
        }
        func latest(_ gaps: [NetWorthHistoryGap]) -> NetWorthHistoryGap? { gaps.max { $0.before < $1.before } }
        let open = latest(gaps.filter { $0.from == nil })
        let between = gaps.filter { gap in gap.from != nil && open.map { gap.before > $0.before } ?? true }
        var last = latest(between)
        last?.andEarlier = between.count > 1
        return [last, open].compactMap { $0 }
    }

    /// Which counted investment accounts make `days` estimated, and why, the latest estimates first. The reasons aren't
    /// saved with the days: they're worked out again from the same ledger and prices.
    static func investmentGaps(ledger: Ledger, days: [NetWorthDay], prices: MarketPrices, today: DayKey) -> [InvestmentHistoryGap] {
        let estimated = Set(days.filter { $0.investmentsSource == .estimated }.map(\.day))
        guard let from = days.first?.day, !estimated.isEmpty else { return [] }
        let rebuilt = InvestmentBackfill.rebuild(ledger, prices: prices, from: from, today: today)
        return ledger.accounts.filter(\.includeInNetWorth).compactMap { a in
            rebuilt[a.id]?.estimate.map { InvestmentHistoryGap(accountID: a.id, accountName: a.name, estimate: $0) }
        }
        .filter { estimated.contains($0.estimate.stretch.through) }
        .sorted { ($1.estimate.stretch.through, $0.accountName) < ($0.estimate.stretch.through, $1.accountName) }
    }
}

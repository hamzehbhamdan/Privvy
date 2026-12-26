import Foundation

/// How an account's past values were produced.
public enum InvestmentBackfillMethod: String, Sendable {
    /// Today's holdings walked backward through investment transactions, valued at historical closes.
    case holdings
    /// No holdings: the earliest anchor scaled by the S&P 500.
    case indexScaled
    /// No holdings and no index: the earliest anchor carried backward.
    case flat
    /// Nothing to go on.
    case none
}

/// Days an investment account's value is an estimate, and why.
public struct InvestmentEstimate: Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        /// The bank lists no holdings, so there is nothing to price.
        case noHoldings
        /// These funds, by name and largest first, have no price to value them with.
        case noPrices([String])
        /// The rebuilt value didn't match one the account reported.
        case doesNotMatch
        /// The bank left out the shares or the amount of a trade or a holding, or which fund a trade was in.
        case missingAmounts
        /// These funds, by name and largest first, have a trade that may be in the shares from before a split.
        case mayHaveSplit([String])
    }
    /// The latest run of estimated days.
    public var stretch: HistoryStretch
    /// Why its last day is one.
    public var reason: Reason

    public init(stretch: HistoryStretch, reason: Reason) {
        self.stretch = stretch
        self.reason = reason
    }
}

public struct InvestmentBackfillResult: Sendable {
    public var accountID: String
    public var values: [DayKey: Cents]
    /// `.rebuilt` or `.estimated` per day in `values`; `.carried` after the latest anchor when there are no holdings.
    public var sources: [DayKey: InvestmentsSource]
    public var method: InvestmentBackfillMethod
    /// Worst |walk - anchor| / anchor over anchors in range (holdings method only).
    public var maxAnchorErrorFraction: Double?
    /// The latest days before the first live reading that are estimates; nil when none are.
    public var estimate: InvestmentEstimate?

    public init(accountID: String, values: [DayKey: Cents] = [:], sources: [DayKey: InvestmentsSource] = [:],
                method: InvestmentBackfillMethod = .none, maxAnchorErrorFraction: Double? = nil,
                estimate: InvestmentEstimate? = nil) {
        self.accountID = accountID
        self.values = values
        self.sources = sources
        self.method = method
        self.maxAnchorErrorFraction = maxAnchorErrorFraction
        self.estimate = estimate
    }
}

/// Rebuilds investment account values for days before the first live reading (see DECISIONS.md).
public enum InvestmentBackfill {
    static let anchorToleranceFraction = 0.02
    static let anchorToleranceCents: Double = 5_000
    /// A live reading can carry prices this many days old (funds are priced after the close, and a morning sync reads
    /// the last one), or hold the shares of a day this much earlier or later (a trade can reach the balance after the
    /// day it carries, or before it).
    static let readingSlackDays = 3
    /// How far a trade can be from the close and still have been made at it (`countShares`).
    static let tradePriceTolerance = 0.15
    /// A trade's date is usually the day it settled, this many days after it was priced at most.
    static let settlementDays = 3
    /// Rows that change the shares without saying why. Plaid's `split` is a forward one, so a reverse one can be an
    /// adjustment, and either can be filed as shares handed out.
    static let unexplainedSubtypes: Set<String> = ["adjustment", "stock distribution"]
    /// Shares worth less than this, in dollars, are a rounding.
    static let roundingWorth = 1.0

    /// First day to rebuild: the cash series' first day, or the earliest live or statement value if that's earlier,
    /// so statements older than the bank history still shape the chart. Never more than `maxDays` back.
    public static func windowStart(cashStart: DayKey, anchors: [BalanceSnapshot], today: DayKey,
                                   maxDays: Int = CashSeries.defaultWindowDays) -> DayKey {
        let earliest = anchors.filter { $0.source == .live || $0.source == .statement }.map(\.day).min()
        let start = min(cashStart, earliest ?? cashStart)
        return max(start, today.adding(days: -maxDays))
    }

    public static func isCash(_ security: Security?) -> Bool {
        guard let s = security else { return false }
        return s.type == "cash" || (s.ticker?.hasPrefix("CUR:") ?? false)
    }

    /// True for a row that moved shares without saying of what. The units of a `cash` or `fee` row are money, and so are a
    /// transfer's when there are as many as its dollars. An `adjustment` is a change in shares, whichever type it's under.
    static func namesNoFund(_ t: InvestmentTxn) -> Bool {
        guard t.securityID == nil else { return false }
        switch t.type {
        case "buy", "sell": return t.quantity != 0 || t.amountCents != 0
        case "cash", "fee": return t.subtype == "adjustment" && t.quantity != 0
        default: return t.subtype == "split" || abs(t.quantity * 100) != abs(Decimal(t.amountCents)) && t.quantity != 0
        }
    }

    /// One account's value for each day from `start`. With holdings it's their walk back through the trades, checked
    /// against the balances the account reported (`HistoryFit`, as bank accounts are): where one doesn't match, the days
    /// from the match before it to the match after it are scaled to meet it and marked `.estimated`. So are days when a
    /// fund held has no price, the bank left out a holding's or a later trade's shares or amount or the trade's fund, or a
    /// split may have changed how many shares there were. Without holdings every day but the reported ones is an estimate.
    public static func rebuild(account: Account, holdings: [Holding], securities: [Security], txns: [InvestmentTxn],
                               anchors: [BalanceSnapshot], prices: MarketPrices, from start: DayKey,
                               today: DayKey) -> InvestmentBackfillResult {
        let id = account.id
        guard start <= today else { return InvestmentBackfillResult(accountID: id) }
        let days = DayRange(start, today).days
        let myHoldings = holdings.filter { $0.accountID == id }
        let realAnchors = pickAnchors(anchors.filter { $0.accountID == id }, start: start, today: today)
        let indexAligned: [Double?]? = prices.index.flatMap { $0.isEmpty ? nil : IndexSeries.align($0, to: days) }

        var estimate: [Double]
        var unpriced: [[String]] = []  // holdings method: per day, the funds held without a real price
        var missingBefore: DayKey?     // holdings method: the bank left out something that days before this need
        var unsure: [(fund: String, before: DayKey)] = []   // holdings method: the funds whose count is a guess before a day
        var matched = Set<DayKey>()    // anchors the walk agrees with
        let method: InvestmentBackfillMethod
        var errorFraction: Double?

        if !myHoldings.isEmpty {
            method = .holdings
            let liveDays = Set(realAnchors.filter { $0.source == .live }.map { $0.day.days(since: start) })
            let walk = walkHoldings(accountID: id, holdings: myHoldings, securities: securities, txns: txns,
                                    prices: prices, days: days, indexAligned: indexAligned,
                                    payroll: fundedByUnreportedPayroll(account: account, txns: txns, from: start),
                                    liveDays: liveDays)
            estimate = walk.values
            unpriced = walk.unpriced
            missingBefore = walk.missingBefore
            unsure = walk.unsure
            var worst = 0.0
            let checks = realAnchors.map { a in
                let anchor = Double(a.balanceCents), rebuilt = walked(for: a, in: walk, at: a.day.days(since: start))
                let err = abs(rebuilt - anchor)
                if anchor != 0 { worst = max(worst, err / abs(anchor)) }
                let matches = err <= max(anchorToleranceFraction * abs(anchor), anchorToleranceCents)
                return HistoryCheckResult(accountID: id, day: a.day, knownCents: a.balanceCents,
                                          rebuiltCents: matches ? a.balanceCents : Cents(rebuilt.rounded()), anchorSource: a.source,
                                          checkedAt: .distantPast)
            }
            errorFraction = realAnchors.isEmpty ? nil : worst
            // Unlike a bank balance, a miss with no match before it is never timing: the days before the first reading
            // are the ones shown, and money can leave the account right after it.
            let fits = checks.map { (day: $0.day, fit: HistoryCheck.fit($0, among: checks, today: today)) }
            if let firstMatch = fits.first(where: { $0.fit == .match })?.day {
                matched = Set(fits.filter { $0.fit != .off && $0.day >= firstMatch }.map(\.day))
            }
        } else if let first = realAnchors.first {
            let base = Double(first.balanceCents)
            let firstClose = indexAligned?.compactMap { $0 }.first
            if let idx = indexAligned, let firstClose,
               let baseIdx = idx[first.day.days(since: start)] ?? Optional(firstClose), baseIdx > 0 {
                method = .indexScaled
                estimate = idx.map { base * (($0 ?? firstClose) / baseIdx) }
            } else {
                method = .flat
                estimate = Array(repeating: base, count: days.count)
            }
        } else {
            return InvestmentBackfillResult(accountID: id, method: .none)
        }

        estimate = pin(estimate, anchors: realAnchors, matched: matched, start: start)
        var values: [DayKey: Cents] = [:]
        var sources: [DayKey: InvestmentsSource] = [:]
        let anchorDays = Set(realAnchors.map(\.day))
        let missed = method == .holdings ? daysNextToAMiss(days, anchors: anchorDays, matched: matched) : []
        // Why a day's value is an estimate; nil when it isn't one.
        func reason(_ i: Int) -> InvestmentEstimate.Reason? {
            guard method == .holdings else { return .noHoldings }
            if missed.contains(days[i]) { return .doesNotMatch }
            if !unpriced[i].isEmpty { return .noPrices(unpriced[i]) }
            if let missingBefore, days[i] < missingBefore { return .missingAmounts }
            let guessed = unsure.filter { days[i] < $0.before }.map(\.fund)
            return guessed.isEmpty ? nil : .mayHaveSplit(guessed)
        }
        for (i, day) in days.enumerated() {
            values[day] = Cents(max(0, estimate[i]).rounded())
            sources[day] = anchorDays.contains(day) || reason(i) == nil ? .rebuilt : .estimated
        }
        for a in realAnchors { values[a.day] = max(0, a.balanceCents) }
        // Without holdings there's nothing to value after the latest anchor: carry it, as live readings are carried
        // between syncs, so the chart ends at the account's balance instead of an index guess.
        if method != .holdings, let last = realAnchors.last {
            for day in days where day > last.day {
                values[day] = max(0, last.balanceCents)
                sources[day] = .carried
            }
        }
        // Live readings take over from the first one, so only the days before it are ever shown.
        let shown = realAnchors.first { $0.source == .live }?.day.days(since: start) ?? days.count
        var latest: InvestmentEstimate?
        if let last = (0..<shown).last(where: { sources[days[$0]] == .estimated }), let why = reason(last) {
            // A reported balance inside the run doesn't end it.
            let known = (0..<last).last { sources[days[$0]] != .estimated && !anchorDays.contains(days[$0]) }
            let from = known.flatMap { k in days[(k + 1)...].first { sources[$0] == .estimated } }
            latest = InvestmentEstimate(stretch: HistoryStretch(from: from, through: days[last]), reason: why)
        }
        return InvestmentBackfillResult(accountID: id, values: values, sources: sources, method: method,
                                        maxAnchorErrorFraction: errorFraction, estimate: latest)
    }

    /// Days whose nearest anchor on either side is one the walk misses.
    private static func daysNextToAMiss(_ days: [DayKey], anchors: Set<DayKey>, matched: Set<DayKey>) -> Set<DayKey> {
        var out = Set<DayKey>()
        func pass(_ ordered: some Sequence<DayKey>) {
            var afterMiss = false
            for day in ordered {
                if anchors.contains(day) { afterMiss = !matched.contains(day) }
                if afterMiss { out.insert(day) }
            }
        }
        pass(days)
        pass(days.reversed())
        return out
    }

    /// The walk's value to compare with a reported balance: a statement's own day; for a live reading, whichever comes
    /// closest of its day, the `readingSlackDays` before it, and the shares of the days around it at its own day's
    /// prices. Never a later day's value: a rise after the reading would pass for money missing from it.
    private static func walked(for anchor: BalanceSnapshot, in walk: Walk, at i: Int) -> Double {
        guard anchor.source == .live else { return walk.values[i] }
        let near = walk.values[max(0, i - readingSlackDays)...i] + (walk.sharesAround[i] ?? [])
        let known = Double(anchor.balanceCents)
        return near.min { abs($0 - known) < abs($1 - known) } ?? walk.values[i]
    }

    /// `rebuild` for every investment account in `ledger`.
    public static func rebuild(_ ledger: Ledger, prices: MarketPrices, from start: DayKey, today: DayKey) -> [String: InvestmentBackfillResult] {
        let investments = ledger.accounts.filter { $0.kind == .investment }
        return Dictionary(investments.map { account in
            (account.id, rebuild(account: account, holdings: ledger.holdings, securities: ledger.securities,
                                 txns: ledger.investmentTxns.filter { $0.accountID == account.id }, anchors: ledger.snapshots,
                                 prices: prices, from: start, today: today))
        }, uniquingKeysWith: { a, _ in a })
    }

    /// The tickers to look up for `ledger`'s funds: the ones held now, and the ones traded since the chart can start,
    /// which were held on some of its days.
    public static func tickersNeedingPrices(_ ledger: Ledger, today: DayKey) -> [String: String] {
        let earliest = today.adding(days: -CashSeries.defaultWindowDays)
        return tickersNeedingPrices(holdings: ledger.holdings, txns: ledger.investmentTxns.filter { $0.day >= earliest },
                                    securities: ledger.securities)
    }

    /// securityID → ticker, as Yahoo writes it, for the securities in `holdings` and `txns` that Yahoo may have.
    static func tickersNeedingPrices(holdings: [Holding], txns: [InvestmentTxn], securities: [Security]) -> [String: String] {
        let byID = Dictionary(securities.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-^")
        var out: [String: String] = [:]
        for id in Set(holdings.map(\.securityID)).union(txns.filter { $0.quantity != 0 }.compactMap(\.securityID)) {
            guard let s = byID[id], !isCash(s) else { continue }
            var t = (s.ticker ?? "").trimmingCharacters(in: .whitespaces).uppercased()
            guard !t.isEmpty, t.count <= 12, !t.hasPrefix("CUR:"),
                  t.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { continue }
            // Share classes: Plaid's BRK.B is Yahoo's BRK-B. Longer endings and other letters are exchanges (VOD.L).
            if t.hasSuffix(".A") || t.hasSuffix(".B") { t = t.dropLast(2) + "-" + t.suffix(1) }
            out[id] = t
        }
        return out
    }

    // MARK: Payroll-funded plans

    /// Workplace plans, funded straight from paychecks.
    static let payrollSubtypes: Set<String> = ["401a", "401k", "403b", "457b", "roth 401k", "pension", "profit sharing plan",
                                               "retirement", "thrift savings plan", "keogh", "sarsep", "simple ira"]
    /// Rows that bring money into an account from outside.
    static let moneyInSubtypes: Set<String> = ["contribution", "deposit", "transfer", "rollover"]

    /// True for a workplace plan that reports buys but none of the money coming in. Walking such a plan back from
    /// today would turn every payroll buy into cash that was never there, so past values would stay near today's.
    public static func fundedByUnreportedPayroll(account: Account, txns: [InvestmentTxn], from start: DayKey) -> Bool {
        guard payrollSubtypes.contains((account.subtype ?? "").lowercased()) else { return false }
        let mine = txns.filter { $0.accountID == account.id && $0.day >= start }
        let buys = mine.contains { $0.type == "buy" && ($0.amountCents > 0 || $0.reportedAmountCents == nil) }
        let moneyIn = mine.contains { t in
            t.amountCents < 0 && t.quantity == 0
                && (t.type == "transfer" || (t.type == "cash" && moneyInSubtypes.contains((t.subtype ?? "").lowercased())))
        }
        return buys && !moneyIn
    }

    /// End-of-day cash for a payroll-funded plan. Money doesn't sit idle: a buy is paid from cash on hand (sale
    /// proceeds, dividends) and the rest by that day's paycheck contribution. Cash today that this doesn't explain
    /// was there from the start; cash it leaves over was paid out. The walk undoes no shares for the rows in `leftAlone`:
    /// before such a sale its money stands in for what was sold, and such a buy's shares stand in for its money.
    static func payrollCash(days: [DayKey], byDay: [DayKey: [InvestmentTxn]], skip: (InvestmentTxn) -> Bool,
                            leftAlone: (InvestmentTxn) -> Bool, cashToday: Double) -> [Double] {
        var cash = 0.0
        var out = [Double](repeating: 0, count: days.count)
        for (i, day) in days.enumerated() {
            // Money in first, so a same-day sale pays for a same-day buy.
            for t in (byDay[day] ?? []).sorted(by: { $0.amountCents < $1.amountCents }) where !skip(t) {
                if leftAlone(t) {
                    if t.amountCents >= 0 { continue }
                    for before in 0..<i { out[before] -= Double(t.amountCents) }
                }
                cash = max(0, cash - Double(t.amountCents))
            }
            out[i] = cash
        }
        let unexplained = cashToday - (out.last ?? 0)
        return out.map { max(0, $0 + unexplained) }
    }

    // MARK: Anchors

    /// One real anchor per day (live beats statement), within the window, ascending.
    private static func pickAnchors(_ snaps: [BalanceSnapshot], start: DayKey, today: DayKey) -> [BalanceSnapshot] {
        var byDay: [DayKey: BalanceSnapshot] = [:]
        for s in snaps where (s.source == .live || s.source == .statement) && s.day >= start && s.day <= today {
            if let existing = byDay[s.day], existing.source == .live { continue }
            byDay[s.day] = s
        }
        return byDay.values.sorted { $0.day < $1.day }
    }

    /// Multiplies the estimate by a factor interpolated between the anchor/estimate ratios at each anchor, 1 at a
    /// `matched` one, so days between two of those stay as they are.
    private static func pin(_ estimate: [Double], anchors: [BalanceSnapshot], matched: Set<DayKey>, start: DayKey) -> [Double] {
        guard anchors.contains(where: { !matched.contains($0.day) }) else { return estimate }
        let pts: [(Int, Double)] = anchors.map { a in
            let i = a.day.days(since: start)
            let e = estimate[i]
            return (i, e > 0 && !matched.contains(a.day) ? Double(a.balanceCents) / e : 1)
        }
        var out = estimate
        for i in estimate.indices {
            let factor: Double
            if i <= pts[0].0 {
                factor = pts[0].1
            } else if i >= pts[pts.count - 1].0 {
                factor = pts[pts.count - 1].1
            } else {
                var k = 0
                while pts[k + 1].0 < i { k += 1 }
                let (i0, r0) = pts[k], (i1, r1) = pts[k + 1]
                factor = r0 + (r1 - r0) * Double(i - i0) / Double(i1 - i0)
            }
            out[i] = estimate[i] * factor
        }
        return out
    }

    // MARK: Holdings walk

    private static func double(_ d: Decimal) -> Double { NSDecimalNumber(decimal: d).doubleValue }

    /// One account's holdings walked back, by index into the days walked.
    private struct Walk {
        var values: [Double]
        /// The funds held that day without a real price, largest first.
        var unpriced: [[String]]
        /// Days before this one depend on shares, an amount or a fund's name the bank left out.
        var missingBefore: DayKey?
        /// The funds whose share count is a guess before a day (`ShareCount.unsureBefore`), largest first.
        var unsure: [(fund: String, before: DayKey)] = []
        /// For each day asked for, the shares and cash of the `readingSlackDays` days either side at that day's prices.
        var sharesAround: [Int: [Double]] = [:]
    }

    /// A fund's rows counted in today's shares, the unit its closes are in: Yahoo adjusts them for later splits.
    private struct ShareCount {
        /// The shares each row moved, by row id. A split moves none.
        var moved: [String: Decimal] = [:]
        /// Held before the oldest row.
        var left: Decimal
        /// Some trade was made at the close.
        var agrees = false
        /// How many shares were held before this day is a guess; nil when it isn't on any day.
        var unsureBefore: DayKey?

        mutating func doubt(before day: DayKey?) {
            if let day { unsureBefore = max(unsureBefore ?? day, day) }
        }
    }

    /// Counts a fund's rows in today's shares, walking back from the ones held `today`.
    ///
    /// A trade at the close was made in today's shares. One before a split was made in the old ones, at a price as many
    /// times higher. Plaid lists a forward split as shares coming in, but doesn't say what their number counts, that every
    /// bank lists one, or how a reverse one shows. So the splits' rows only suggest how many of today's shares an old one
    /// is, and the price of the trade before them has to agree. A trade whose price doesn't settle which shares it was in
    /// counts as the ones its dollars bought, and the days before it are in doubt.
    private static func countShares(held today: Decimal, rows: [InvestmentTxn], closes: [Double?], from start: DayKey) -> ShareCount {
        var count = ShareCount(left: today)
        var unit = Decimal(1)       // today's shares in one of the shares traded, at the row reached
        var split: (added: Decimal, day: DayKey)?   // the splits passed since a trade was last counted in old shares
        var unexplained: DayKey?    // the latest one among them that the bank doesn't call a split
        var unpriced: DayKey?       // the latest trade without a price since one at the close

        // What shares of the unit reached were worth that day, in dollars.
        let firstClose = closes.compactMap { $0 }.first ?? 0
        func worth(_ shares: Decimal, on day: DayKey) -> Double {
            double(shares * unit) * (closes[day.days(since: start)] ?? firstClose)
        }
        // The unit before a split that added `added` shares and left `after`. Nil when prices couldn't tell the two units
        // apart, or when next to nothing was held on one side: a split leaves shares on both.
        func unitBefore(adding added: Decimal, leaving after: Decimal, on day: DayKey) -> Decimal? {
            let before = after - added
            guard worth(min(before, after), on: day) >= roundingWorth, abs(double(after / before) - 1) > tradePriceTolerance else { return nil }
            return unit * after / before
        }

        // A trade's price over the closes it may have been made at, the latest one last.
        func ratios(_ t: InvestmentTxn) -> [Double] {
            guard t.price > 0, t.day >= start else { return [] }
            let i = t.day.days(since: start)
            return closes[max(0, i - settlementDays)...i].compactMap { $0.map { double(t.price) / $0 } }
        }
        func atClose(_ t: InvestmentTxn, _ unit: Decimal) -> Bool {
            ratios(t).contains { abs($0 / double(unit) - 1) <= tradePriceTolerance }
        }
        // A purchase below the close, as from an employee plan or an option. At about half the close or less it may come
        // before a reverse split instead, unless it bought the first shares there were or an older trade was at the close.
        func atDiscount(_ t: InvestmentTxn, _ unit: Decimal, nearSplit: Bool) -> Bool {
            guard t.quantity > 0, let ratio = ratios(t).last.map({ $0 / double(unit) }), ratio < 1 else { return false }
            if ratio * 2 > 1 + tradePriceTolerance { return true }
            let bought = double(t.quantity * unit), older = rows.filter { $0.day < t.day && $0.subtype != "split" }
            return !nearSplit && (older.contains { atClose($0, unit) }
                || older.isEmpty && unpriced == nil && abs(double(count.left) - bought) <= 0.01 * bought)
        }

        func isUnexplained(_ t: InvestmentTxn) -> Bool {
            unexplainedSubtypes.contains(t.subtype ?? "") && t.price == 0 && t.amountCents == 0
        }
        // A large change nobody explains may be a split, by itself or with the ones around its day (the old shares out, the
        // new ones in). It isn't one when an older sale was at the close in today's shares, and no older trade at the price
        // from before such a split. A purchase at the close may have been a discount before it.
        func maySplit(_ t: InvestmentTxn) -> Bool {
            guard isUnexplained(t) else { return false }
            let around = rows.filter { abs($0.day.days(since: t.day)) <= settlementDays }
            let older = rows.filter { $0.day < t.day.adding(days: -settlementDays) }
            let added = around.filter(isUnexplained).reduce(Decimal(0)) { $0 + $1.quantity }
            // The shares after it, with each trade around its day on either side of it.
            var held = [count.left / unit]
            for trade in around.reversed() where trade.subtype != "split" && !isUnexplained(trade) && count.moved[trade.id] == nil {
                held.append(held[held.count - 1] - trade.quantity)
            }
            return held.contains { after in
                guard let old = unitBefore(adding: added, leaving: after, on: t.day) else { return false }
                return older.contains { atClose($0, old) && !atClose($0, unit) }
                    || !older.contains { $0.quantity < 0 && atClose($0, unit) && !atClose($0, old) }
            }
        }

        // Newest first. A split is passed ahead of the trades it may still have been before.
        func passed(_ t: InvestmentTxn) -> (DayKey, Int) {
            t.subtype == "split" || isUnexplained(t) ? (t.day.adding(days: settlementDays), 1) : (t.day, 0)
        }
        for t in rows.sorted(by: { passed($0) > passed($1) }) where t.day >= start {
            let guessed = maySplit(t)
            if t.subtype == "split" || guessed {
                split = ((split?.added ?? 0) + t.quantity, t.day)
                if guessed { unexplained = unexplained ?? t.day }
                count.moved[t.id] = 0
                continue
            }
            // Says nothing about a split, and too small to matter if it's in the wrong shares.
            if t.price == 0, abs(worth(t.quantity, on: t.day)) < roundingWorth {
                count.moved[t.id] = t.quantity * unit
                count.left -= t.quantity * unit
                continue
            }
            // The unit before those splits, if their rows add up to one.
            let old = split.flatMap { unitBefore(adding: $0.added, leaving: count.left / unit, on: $0.day) }
            // A split's row can carry another day than the split, so a trade this close can be on either side of it.
            let near = split.map { t.day >= $0.day.adding(days: -settlementDays) } ?? false
            let isNew = (split == nil || near) && (atClose(t, unit) || atDiscount(t, unit, nearSplit: near))
            let isOld = old.map { atClose(t, $0) || !(near && atClose(t, unit)) && atDiscount(t, $0, nearSplit: near) } ?? false
            if isNew != isOld {
                if isOld { (unit, split) = (old ?? unit, nil) }
                if atClose(t, unit) {
                    count.agrees = true
                    unpriced = nil
                    if isOld { unexplained = nil }
                }
            } else if let ratio = ratios(t).last {
                for day in [t.day, unpriced, unexplained] { count.doubt(before: day) }
                (unit, split) = (Decimal(ratio), nil)
            } else if split != nil {
                count.doubt(before: t.day)
                (unit, split) = (old ?? unit, nil)
            } else {
                unpriced = unpriced ?? t.day
            }
            count.moved[t.id] = t.quantity * unit
            count.left -= t.quantity * unit
        }
        count.doubt(before: unexplained)
        return count
    }

    private static func walkHoldings(accountID: String, holdings: [Holding], securities: [Security], txns: [InvestmentTxn],
                                     prices: MarketPrices, days: [DayKey], indexAligned: [Double?]?,
                                     payroll: Bool = false, liveDays: Set<Int> = []) -> Walk {
        let byID = Dictionary(securities.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let today = days[days.count - 1]

        var qty: [String: Decimal] = [:]
        var cash: Int64 = 0
        var basePrice: [String: Double] = [:]   // today's holding price per held non-cash security
        var missingBefore: DayKey?
        var uncounted = Set<String>()   // held, but nobody knows how many shares: today's value stands in for them
        for h in holdings {
            let countless = h.incomplete == true && h.quantity == 0
            if isCash(byID[h.securityID]) || countless {
                cash += h.valueCents
                if countless { uncounted.insert(h.securityID) }
                if h.incomplete == true { missingBefore = today.adding(days: 1) }
            } else {
                qty[h.securityID, default: 0] += h.quantity
                basePrice[h.securityID] = double(h.price)
            }
        }

        var byDay: [DayKey: [InvestmentTxn]] = [:]
        var rows: [String: [InvestmentTxn]] = [:]   // a security's splits and trades, oldest first
        for t in txns.sorted(by: { $0.day < $1.day }) where t.accountID == accountID && t.day <= today {
            if namesNoFund(t) { missingBefore = max(missingBefore ?? t.day, t.day) }
            // Not a dividend, whose price can be its amount per share.
            if let s = t.securityID, t.quantity != 0 || t.subtype == "split" { rows[s, default: []].append(t) }
            if t.subtype != "split" { byDay[t.day, default: []].append(t) }
        }

        var aligned: [String: [Double?]] = [:]
        var moved: [String: Decimal] = [:]   // today's shares per row, for the funds with closes
        var unsure: [(fund: String, before: DayKey, value: Double)] = []
        for (sid, closes) in prices.bySecurity where !closes.isEmpty {
            let series = IndexSeries.align(closes, to: days)
            let count = countShares(held: qty[sid] ?? 0, rows: rows[sid] ?? [], closes: series, from: days[0])
            if let base = basePrice[sid] {
                if let day = count.unsureBefore {
                    unsure.append((byID[sid]?.name ?? "a fund", day, abs(double(qty[sid] ?? 0) * base)))
                }
            } else if !count.agrees || count.unsureBefore != nil || count.left < -0.01 {
                continue   // a ticker can pass to another company: a sold fund's closes count only when all its trades fit
            }
            aligned[sid] = series
            moved.merge(count.moved) { a, _ in a }
        }
        let todayIdx = indexAligned?[days.count - 1]

        func price(_ sid: String, _ i: Int) -> (Double, Bool) {
            if let p = aligned[sid]?[i] { return (p, true) }
            if let base = basePrice[sid] {
                if let idx = indexAligned?[i], let t = todayIdx, t > 0 { return (base * idx / t, false) }
                return (base, false)
            }
            return (rows[sid]?.last { $0.price > 0 && $0.subtype != "split" }.map { double($0.price) } ?? 0, false)   // no longer held
        }

        // Shares of a cash-like fund are already inside the cash pool: buying them moves money within it.
        func isTrade(_ t: InvestmentTxn) -> Bool { t.type == "buy" || t.type == "sell" }
        func movesCashOnly(_ t: InvestmentTxn) -> Bool {
            guard let sid = t.securityID, t.quantity != 0 || t.incomplete == true && isTrade(t) else { return false }
            return isCash(byID[sid])
        }
        // A trade turns cash into shares or back. With one side of it unknown, undoing the other would change what the
        // account was worth, so neither is. Money and shares that came in or went out are undone as far as they're known.
        func leftAlone(_ t: InvestmentTxn) -> Bool {
            if t.quantity != 0, let sid = t.securityID, uncounted.contains(sid) { return true }
            return movesCashOnly(t) || t.incomplete == true && !["cash", "fee", "transfer"].contains(t.type)
                || isTrade(t) && namesNoFund(t)
        }
        for (day, moves) in byDay where moves.contains(where: { $0.incomplete == true && !(isTrade($0) && movesCashOnly($0)) }) {
            missingBefore = max(missingBefore ?? day, day)
        }
        let payrollCash = payroll ? Self.payrollCash(days: days, byDay: byDay, skip: movesCashOnly, leftAlone: leftAlone,
                                                     cashToday: Double(cash)) : nil

        // What the account holds at a day's end is worth at the prices of day `i`, and the funds in it without one.
        func worth(_ held: (qty: [String: Decimal], cash: Double), at i: Int) -> (cents: Double, missing: [(name: String, value: Double)]) {
            var total = held.cash
            var missing: [(name: String, value: Double)] = []
            for (sid, q) in held.qty {
                let qd = double(q)
                if abs(qd) < 1e-6 { continue }
                let (p, isReal) = price(sid, i)
                total += qd * p * 100   // dollars to cents
                if !isReal { missing.append((byID[sid]?.name ?? "a fund it no longer lists", qd * p)) }
            }
            return (max(0, total), missing)
        }

        var walk = Walk(values: Array(repeating: 0, count: days.count), unpriced: Array(repeating: [], count: days.count),
                        missingBefore: missingBefore,
                        unsure: unsure.sorted { ($1.value, $0.fund) < ($0.value, $1.fund) }.map { ($0.fund, $0.before) })
        var i = days.count - 1
        while i >= 0 {
            let held = (qty: qty, cash: payrollCash?[i] ?? Double(cash))
            let (cents, missing) = worth(held, at: i)
            walk.values[i] = cents
            walk.unpriced[i] = missing.sorted { ($1.value, $0.name) < ($0.value, $1.name) }.map(\.name)
            for near in (i - readingSlackDays)...(i + readingSlackDays) where near != i && liveDays.contains(near) {
                walk.sharesAround[near, default: []].append(worth(held, at: near).cents)
            }
            for t in byDay[days[i]] ?? [] {
                if leftAlone(t) { continue }
                if let sid = t.securityID, t.quantity != 0 {
                    var q = (qty[sid] ?? 0) - (moved[t.id] ?? t.quantity)
                    if abs(double(q)) < 1e-6 { q = 0 }
                    qty[sid] = q
                }
                cash += t.amountCents
            }
            i -= 1
        }
        return walk
    }
}

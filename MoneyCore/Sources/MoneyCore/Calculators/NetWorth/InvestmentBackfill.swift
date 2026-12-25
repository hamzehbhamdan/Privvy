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
    /// How far a sold fund's trades can be from that day's close and still vouch for its closes (`closesFit`).
    static let soldPriceTolerance = 0.15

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

    /// One account's value for each day from `start`. With holdings it's their walk back through the trades, checked
    /// against the balances the account reported (`HistoryFit`, as bank accounts are): where one doesn't match, the days
    /// from the match before it to the match after it are scaled to meet it and marked `.estimated`. So are days when a
    /// fund held has no price. Without holdings every day but the reported ones is an estimate.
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
            return unpriced[i].isEmpty ? nil : .noPrices(unpriced[i])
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
        let buys = mine.contains { $0.type == "buy" && $0.amountCents > 0 }
        let moneyIn = mine.contains { t in
            t.amountCents < 0 && t.quantity == 0
                && (t.type == "transfer" || (t.type == "cash" && moneyInSubtypes.contains((t.subtype ?? "").lowercased())))
        }
        return buys && !moneyIn
    }

    /// End-of-day cash for a payroll-funded plan. Money doesn't sit idle: a buy is paid from cash on hand (sale
    /// proceeds, dividends) and the rest by that day's paycheck contribution. Cash today that this doesn't explain
    /// was there from the start; cash it leaves over was paid out.
    static func payrollCash(days: [DayKey], byDay: [DayKey: [InvestmentTxn]], skip: (InvestmentTxn) -> Bool,
                            cashToday: Double) -> [Double] {
        var cash = 0.0
        var out = [Double](repeating: 0, count: days.count)
        for (i, day) in days.enumerated() {
            // Money in first, so a same-day sale pays for a same-day buy.
            for t in (byDay[day] ?? []).sorted(by: { $0.amountCents < $1.amountCents }) where !skip(t) {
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
        /// For each day asked for, the shares and cash of the `readingSlackDays` days either side at that day's prices.
        var sharesAround: [Int: [Double]] = [:]
    }

    /// Whether the closes found for a fund no longer held are the ones it traded at. Yahoo adjusts closes for later
    /// splits, and a ticker can pass to another company. `trades`: the rows that move its shares.
    ///
    /// Some trade has to agree with that day's close, and every sale does. A purchase can be cheaper (an employee
    /// plan's discount, an option), but one well above the close came before a split. One far below it can come before
    /// a reverse split; then more shares were bought than ever left.
    private static func closesFit(_ closes: [Double?], trades: [InvestmentTxn], from start: DayKey) -> Bool {
        var left = Decimal(0), agrees = false
        for t in trades.sorted(by: { $0.day > $1.day }) {
            left -= t.quantity   // held before this trade
            guard t.price > 0, t.day >= start, let close = closes[t.day.days(since: start)] else { continue }
            let off = double(t.price) / close - 1
            if abs(off) <= soldPriceTolerance { agrees = true } else if off > 0 || t.quantity < 0 { return false }
        }
        return agrees && left > -0.01
    }

    private static func walkHoldings(accountID: String, holdings: [Holding], securities: [Security], txns: [InvestmentTxn],
                                     prices: MarketPrices, days: [DayKey], indexAligned: [Double?]?,
                                     payroll: Bool = false, liveDays: Set<Int> = []) -> Walk {
        let byID = Dictionary(securities.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let today = days[days.count - 1]

        var qty: [String: Decimal] = [:]
        var cash: Int64 = 0
        var basePrice: [String: Double] = [:]   // today's holding price per held non-cash security
        for h in holdings {
            if isCash(byID[h.securityID]) {
                cash += h.valueCents
            } else {
                qty[h.securityID, default: 0] += h.quantity
                basePrice[h.securityID] = double(h.price)
            }
        }

        var byDay: [DayKey: [InvestmentTxn]] = [:]
        var trades: [String: [InvestmentTxn]] = [:]   // the rows that move a security's shares, oldest first
        for t in txns.sorted(by: { $0.day < $1.day }) where t.accountID == accountID && t.day <= today {
            if t.subtype == "split" { continue }
            byDay[t.day, default: []].append(t)
            // Not a dividend, whose price can be its amount per share.
            if let s = t.securityID, t.quantity != 0 { trades[s, default: []].append(t) }
        }

        var aligned: [String: [Double?]] = [:]
        for (sid, closes) in prices.bySecurity where !closes.isEmpty {
            let series = IndexSeries.align(closes, to: days)
            if basePrice[sid] == nil, !closesFit(series, trades: trades[sid] ?? [], from: days[0]) { continue }
            aligned[sid] = series
        }
        let todayIdx = indexAligned?[days.count - 1]

        func price(_ sid: String, _ i: Int) -> (Double, Bool) {
            if let p = aligned[sid]?[i] { return (p, true) }
            if let base = basePrice[sid] {
                if let idx = indexAligned?[i], let t = todayIdx, t > 0 { return (base * idx / t, false) }
                return (base, false)
            }
            return (trades[sid]?.last { $0.price > 0 }.map { double($0.price) } ?? 0, false)   // no longer held
        }

        // Shares of a cash-like fund are already inside the cash pool: buying them moves money within it.
        func movesCashOnly(_ t: InvestmentTxn) -> Bool {
            guard let sid = t.securityID, t.quantity != 0 else { return false }
            return isCash(byID[sid])
        }
        let payrollCash = payroll ? Self.payrollCash(days: days, byDay: byDay, skip: movesCashOnly, cashToday: Double(cash)) : nil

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

        var walk = Walk(values: Array(repeating: 0, count: days.count), unpriced: Array(repeating: [], count: days.count))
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
                if movesCashOnly(t) { continue }
                if let sid = t.securityID, t.quantity != 0 {
                    var q = (qty[sid] ?? 0) - t.quantity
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

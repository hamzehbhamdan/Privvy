import Foundation

/// Time-weighted returns for the investment accounts, so money added or withdrawn never reads as a gain or a loss.
///
/// Each day's return is the change in value not explained by money moving in or out, over what was invested that day:
/// `(value today − value yesterday − money in) / (value yesterday + money in)`, summed over the accounts that had a value
/// both days. Days chain into a growth index (1.0 on the first day), and any range's return is the ratio of its ends,
/// which is how fund and index returns are quoted.
public enum InvestmentReturns {
    /// Cash rows that bring money in from outside or send it out.
    static let flowCashSubtypes: Set<String> = ["contribution", "deposit", "withdrawal", "rollover", "transfer"]
    /// Transfer rows that are corporate actions inside the account, not money moving.
    static let corporateActions: Set<String> = ["split", "merger", "spin off", "exercise", "assignment", "expire",
                                                "adjustment", "trade", "stock distribution"]
    /// For an account with no investment transactions at all, a one-day change bigger than this is money moved.
    static let unexplainedJump = 0.15

    /// Net money into one account per day (positive in, negative out): contributions, deposits, withdrawals, cash and
    /// in-kind transfers, and for workplace plans that report only their buys, the paycheck money that paid for them.
    public static func flows(account: Account, txns: [InvestmentTxn], securities: [Security], from start: DayKey,
                             today: DayKey) -> [DayKey: Cents] {
        let mine = txns.filter { $0.accountID == account.id && $0.day >= start && $0.day <= today }
        let byID = Dictionary(securities.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [DayKey: Cents] = [:]
        for t in mine {
            var flow = cashFlow(t)
            if flow == 0, t.type.lowercased() == "transfer", !corporateActions.contains((t.subtype ?? "").lowercased()),
               t.quantity != 0, t.amountCents == 0, !InvestmentBackfill.isCash(t.securityID.flatMap { byID[$0] }) {
                // Shares moved in or out in kind: worth what they were priced at.
                let value = NSDecimalNumber(decimal: t.quantity * t.price * 100).doubleValue
                flow = Cents(value.rounded())
            }
            if flow != 0 { out[t.day, default: 0] += flow }
        }
        if InvestmentBackfill.fundedByUnreportedPayroll(account: account, txns: txns, from: start) {
            for (day, cents) in payrollContributions(mine, securities: byID) { out[day, default: 0] += cents }
        }
        return out
    }

    /// Cash one row moves into the account (positive) or out of it (negative): contributions, deposits, withdrawals,
    /// rollovers and cash transfers. Zero for everything else, including shares moved in kind.
    public static func cashFlow(_ t: InvestmentTxn) -> Cents {
        let type = t.type.lowercased(), sub = (t.subtype ?? "").lowercased()
        if type == "cash", flowCashSubtypes.contains(sub) { return -t.amountCents }
        if type == "transfer", !corporateActions.contains(sub) { return -t.amountCents }
        return 0
    }

    /// The days money may have moved in or out by an amount nobody knows: the bank left it out, or shares moved in kind
    /// without a price. Shares of an unnamed fund count too: the rebuilt days don't show them moving. A payout, fee, trade
    /// or corporate action isn't outside money, except a workplace plan's buys.
    public static func unknownFlowDays(account: Account, txns: [InvestmentTxn], securities: [Security], from start: DayKey,
                                       today: DayKey) -> Set<DayKey> {
        let byID = Dictionary(securities.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let payroll = InvestmentBackfill.fundedByUnreportedPayroll(account: account, txns: txns, from: start)
        func isUnknown(_ t: InvestmentTxn) -> Bool {
            let sub = (t.subtype ?? "").lowercased()
            switch t.type.lowercased() {
            case "buy": return payroll && (t.incomplete == true || InvestmentBackfill.namesNoFund(t))
            case "sell", "fee": return false
            case "cash": return t.incomplete == true && (sub.isEmpty || flowCashSubtypes.contains(sub))
            case "transfer":
                guard !corporateActions.contains(sub), t.amountCents == 0,
                      t.quantity * t.price == 0 || t.securityID == nil else { return false }
                return t.incomplete == true || t.quantity != 0 && !InvestmentBackfill.isCash(t.securityID.flatMap { byID[$0] })
            default: return t.incomplete == true
            }
        }
        return Set(txns.filter { $0.accountID == account.id && $0.day >= start && $0.day <= today && isUnknown($0) }.map(\.day))
    }

    /// The paycheck money behind a workplace plan's buys: what each buy cost beyond the cash already in the plan
    /// (sale proceeds, dividends). Same forward pass as the plan's rebuilt cash (`InvestmentBackfill.payrollCash`).
    static func payrollContributions(_ txns: [InvestmentTxn], securities: [String: Security]) -> [DayKey: Cents] {
        var cash: Cents = 0
        var out: [DayKey: Cents] = [:]
        let byDay = Dictionary(grouping: txns.filter { $0.subtype != "split" }, by: \.day)
        for day in byDay.keys.sorted() {
            for t in (byDay[day] ?? []).sorted(by: { $0.amountCents < $1.amountCents }) {
                if let sid = t.securityID, t.quantity != 0, InvestmentBackfill.isCash(securities[sid]) { continue }
                if t.amountCents > 0 {
                    let fromPay = max(0, t.amountCents - cash)
                    if fromPay > 0 { out[day, default: 0] += fromPay }
                }
                cash = max(0, cash - t.amountCents)
            }
        }
        return out
    }

    /// One account's value on a day, and whether it was measured that day (a sync reading, or a rebuilt or estimated
    /// day) rather than carried forward from an earlier one.
    public struct Point: Sendable, Equatable {
        public var cents: Cents
        public var observed: Bool
        public init(cents: Cents, observed: Bool) {
            self.cents = cents
            self.observed = observed
        }
    }

    /// Growth index per day (1.0 on the first day any account has a value). `values[id][i]` is account `id` on `days[i]`.
    /// Money that moves while an account's value is only carried is applied on its next measured day, so a deposit
    /// made between syncs doesn't show as a dip and then a jump. An account that starts partway through (newly linked)
    /// joins without counting as a gain. Accounts in `withoutFlowData` have no transactions to say when money moved,
    /// so a one-day change of more than 15% there is taken as money moved. On an account's `unknownFlows` days any change is.
    public static func growth(days: [DayKey], values: [String: [Point?]], flows: [String: [DayKey: Cents]],
                              unknownFlows: [String: Set<DayKey>] = [:], withoutFlowData: Set<String> = []) -> [Double?] {
        var out = [Double?](repeating: nil, count: days.count)
        var index: Double?
        var pending: [String: Cents] = [:]
        var pendingUnknown: Set<String> = []
        for (i, day) in days.enumerated() {
            guard i > 0, let current = index else {
                if values.values.contains(where: { $0[i] != nil }) { index = 1; out[i] = 1 }
                continue
            }
            var gain = 0.0, base = 0.0
            for (id, series) in values {
                guard let now = series[i], let before = series[i - 1] else {   // gone, or joins today
                    pending[id] = nil
                    pendingUnknown.remove(id)
                    continue
                }
                let flowToday = flows[id]?[day] ?? 0
                if unknownFlows[id]?.contains(day) == true { pendingUnknown.insert(id) }
                guard now.observed else {
                    pending[id, default: 0] += flowToday
                    base += Double(before.cents)
                    continue
                }
                let moved = Double((pending[id] ?? 0) + flowToday)
                pending[id] = nil
                var change = Double(now.cents - before.cents) - moved
                var invested = Double(before.cents) + moved
                let jumped = withoutFlowData.contains(id) && moved == 0
                    && abs(Double(now.cents - before.cents)) > unexplainedJump * max(Double(before.cents), 100)
                if pendingUnknown.remove(id) != nil || jumped {
                    change = 0
                    invested = Double(now.cents)
                }
                gain += change
                base += max(0, invested)
            }
            let r = base >= 100 ? gain / base : 0
            index = current * max(0, 1 + r)
            out[i] = index
        }
        return out
    }

    /// Return over a stretch of a growth series: each value against the first one present (0.05 = +5%).
    public static func returns(_ growth: [Double?]) -> [Double?] {
        guard let base = growth.compactMap({ $0 }).first, base > 0 else { return growth.map { _ in nil } }
        return growth.map { $0.map { $0 / base - 1 } }
    }
}

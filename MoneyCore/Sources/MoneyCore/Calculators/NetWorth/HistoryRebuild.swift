import Foundation

/// End-of-day balances rebuilt for one bank, card or loan account (spec 7.6a).
public struct AccountHistory: Sendable, Equatable {
    public var accountID: String
    /// End-of-day balance per day from `coverageStart` through today. Cards and loans are amount owed (positive).
    public var balances: [DayKey: Cents]
    /// What each posted row did to the balance, per day.
    public var changes: [DayKey: [Cents]]
    /// Where the walk ends: the first day with a posted transaction, or an earlier one the balance is known from
    /// (`HistoryCoverage`). Days before it are absent from `balances`.
    public var coverageStart: DayKey?
    /// Posted-only balance today (the walk's starting point); nil when the account has no balance.
    public var postedOnlyToday: Cents?
    /// The pending-inclusion assumption that was used for the start balance (`.yes` or `.no`).
    public var pendingInclusionUsed: PendingInclusion

    public init(accountID: String, balances: [DayKey: Cents] = [:], changes: [DayKey: [Cents]] = [:],
                coverageStart: DayKey? = nil, postedOnlyToday: Cents? = nil, pendingInclusionUsed: PendingInclusion = .no) {
        self.accountID = accountID
        self.balances = balances
        self.changes = changes
        self.coverageStart = coverageStart
        self.postedOnlyToday = postedOnlyToday
        self.pendingInclusionUsed = pendingInclusionUsed
    }
}

/// Reverse walk from today's balance using posted transactions only (spec 7.6a).
public enum HistoryRebuild {
    /// Anchors this close to the rebuilt balance (in cents, inclusive) count as a match.
    public static let toleranceCents: Cents = 100

    /// Posted-only balance today. Pending is taken back out only when it is assumed to be included in `current`
    /// (`override` wins over the account's own setting; unknown is treated as no).
    /// Bank: `current + Σ pending`. Card or loan owed: `current - Σ pending` (Plaid sign, positive = money out).
    public static func startBalance(account: Account, transactions: [Transaction],
                                    override: PendingInclusion? = nil) -> Cents? {
        guard let current = account.currentCents else { return nil }
        guard (override ?? account.currentIncludesPending) == .yes else { return current }
        let pending = transactions.lazy
            .filter { $0.accountID == account.id && $0.pending }
            .reduce(Cents(0)) { $0 + $1.amountCents }
        return account.kind.isLiability ? current - pending : current + pending
    }

    /// Rebuilds end-of-day balances from today back to the first posted transaction, or to `knownFrom` when that's
    /// earlier (`HistoryCoverage.starts`): the balance didn't move on those days.
    /// Bank: `B(d-1) = B(d) + Σ amount(d)`. Card owed: `O(d-1) = O(d) - Σ amount(d)`.
    /// Investment and other accounts are not rebuilt (empty history).
    public static func rebuild(account: Account, transactions: [Transaction], today: DayKey,
                               startBalanceOverride: PendingInclusion? = nil, knownFrom: DayKey? = nil) -> AccountHistory {
        let used: PendingInclusion = (startBalanceOverride ?? account.currentIncludesPending) == .yes ? .yes : .no
        guard account.kind == .depository || account.kind.isLiability,
              let start = startBalance(account: account, transactions: transactions, override: startBalanceOverride)
        else {
            return AccountHistory(accountID: account.id, pendingInclusionUsed: used)
        }
        let sign: Cents = account.kind.isLiability ? 1 : -1
        var changes: [DayKey: [Cents]] = [:]
        for t in transactions where t.accountID == account.id && !t.pending && t.day <= today {
            changes[t.day, default: []].append(sign * t.amountCents)
        }
        guard let firstPosted = changes.keys.min() else {
            return AccountHistory(accountID: account.id, balances: [today: start], coverageStart: nil,
                                  postedOnlyToday: start, pendingInclusionUsed: used)
        }
        let first = min(firstPosted, knownFrom ?? firstPosted)
        var balances: [DayKey: Cents] = [:]
        var balance = start
        var day = today
        while day >= first {
            balances[day] = balance
            balance -= (changes[day] ?? []).reduce(0, +)
            day = day.adding(days: -1)
        }
        return AccountHistory(accountID: account.id, balances: balances, changes: changes, coverageStart: first,
                              postedOnlyToday: start, pendingInclusionUsed: used)
    }

    /// Tries "pending included" and "pending excluded" and returns the one whose rebuild matches at least half of the
    /// usable anchors within $1 (posting delays make some miss either way). Usable anchors are this account's, dated
    /// before today and inside coverage (today's anchor equals `current` and proves nothing). Returns `.unknown` with
    /// no usable anchor, or when both or neither match.
    public static func inferPendingInclusion(account: Account, transactions: [Transaction], anchors: [BalanceSnapshot],
                                             today: DayKey, knownFrom: DayKey? = nil) -> PendingInclusion {
        let mine = anchors.filter { $0.accountID == account.id && $0.day < today }
        func result(_ assumption: PendingInclusion) -> (usable: Int, ok: Bool) {
            let history = rebuild(account: account, transactions: transactions, today: today,
                                  startBalanceOverride: assumption, knownFrom: knownFrom)
            let diffs = mine.compactMap { a in HistoryCheck.rebuilt(for: a, in: history).map { abs($0 - a.balanceCents) } }
            return (diffs.count, diffs.count { $0 <= toleranceCents } * 2 >= diffs.count)
        }
        let yes = result(.yes)
        let no = result(.no)
        guard yes.usable > 0, no.usable > 0 else { return .unknown }
        switch (yes.ok, no.ok) {
        case (true, false): return .yes
        case (false, true): return .no
        default: return .unknown
        }
    }
}

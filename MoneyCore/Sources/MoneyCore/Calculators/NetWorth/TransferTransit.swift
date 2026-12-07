import Foundation

/// Money that has left one counted account and not yet shown up in another (a card payment or a move to
/// savings that posts a few days apart, or is still pending on one side). Without an adjustment, net worth
/// dips for those days and jumps back when the other side lands.
public enum TransferTransit {
    /// Cents to ADD to counted cash net worth on each day (only non-zero days are present).
    ///
    /// - Both legs posted and matched (`pairs`): nothing; `CashSeries` already aligns them.
    /// - One posted transfer-like leg with no counterpart, no older than `maxLagDays`, and a plausible
    ///   counted counterpart account: `leg.amountCents` (Plaid sign cancels the leg) from its day through today.
    ///   Once the lag window passes the leg is treated as a real outflow and nothing is added on any day.
    /// - Posted leg with a pending counterpart: adjusted on days before today; on today only when the pending
    ///   counterpart is not already reflected in its account's reported current balance.
    /// - Unmatched pending leg whose account's current includes pending: adjusted on today only.
    /// - Excluded or hidden accounts, investments and rows the user categorized as non-transfers never take part.
    public static func adjustments(accounts: [Account], transactions: [Transaction], categories: [Category],
                                   pairs: [String: String], today: DayKey,
                                   pendingOverrides: [String: PendingInclusion] = [:],
                                   maxLagDays: Int = 7) -> [DayKey: Cents] {
        let counted = accounts.filter {
            $0.includeInNetWorth && !$0.isHidden && ($0.kind == .depository || $0.kind.isLiability) && $0.currentCents != nil
        }
        guard counted.count >= 2 else { return [:] }
        let byID = Dictionary(counted.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let kinds = Dictionary(categories.map { ($0.id, $0.kind) }, uniquingKeysWith: { a, _ in a })

        let rows = transactions.filter {
            byID[$0.accountID] != nil && $0.amountCents != 0 && $0.day <= today
                && TransferMatcher.isTransferLike($0, kinds: kinds)
        }
        let open = rows.filter { $0.pending || pairs[$0.id] == nil }
        let byTxn = Dictionary(open.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        var partner: [String: String] = [:]
        for (a, b) in TransferMatcher.matchPending(open, categories: categories, accounts: counted) {
            partner[a] = b
            partner[b] = a
        }

        func reflected(_ t: Transaction) -> Bool {
            guard let a = byID[t.accountID] else { return false }
            return (pendingOverrides[a.id] ?? a.currentIncludesPending) == .yes
        }
        func plausible(_ t: Transaction) -> Bool {
            guard let a = byID[t.accountID] else { return false }
            let others = counted.filter { $0.id != a.id }
            if a.kind.isLiability { return others.contains { $0.kind == .depository } }
            // A bank-account leg: a card payment needs a counted card/loan. A plain transfer needs another counted
            // bank account and wording that points at it, so a Zelle or Venmo payment to someone else still
            // counts as money gone the day it leaves.
            if isCardPayment(t, kinds: kinds) { return others.contains { $0.kind.isLiability } }
            let banks = others.filter { $0.kind == .depository }
            return !banks.isEmpty && TransferKeywords.pointsAtOwnAccount(t, masks: banks.compactMap(\.mask))
        }

        var out: [DayKey: Cents] = [:]
        func add(_ cents: Cents, from: DayKey, through: DayKey) {
            guard from <= through else { return }
            for d in DayRange(from, through).days { out[d, default: 0] += cents }
        }

        for t in open {
            if !t.pending {
                if let other = partner[t.id].flatMap({ byTxn[$0] }) {
                    add(t.amountCents, from: t.day, through: today.adding(days: -1))
                    if !reflected(other) { add(t.amountCents, from: today, through: today) }
                } else if plausible(t), today.days(since: t.day) <= maxLagDays {
                    add(t.amountCents, from: t.day, through: today)
                }
            } else if let other = partner[t.id].flatMap({ byTxn[$0] }) {
                // Posted counterparts are handled from their side; pending pairs once, from the lower id.
                guard other.pending, t.id < other.id else { continue }
                if reflected(t) && !reflected(other) { add(t.amountCents, from: today, through: today) }
                if reflected(other) && !reflected(t) { add(other.amountCents, from: today, through: today) }
            } else if reflected(t), plausible(t) {
                add(t.amountCents, from: today, through: today)
            }
        }
        return out.filter { $0.value != 0 }
    }

    /// Card/loan payment wording or category (as opposed to a plain account-to-account transfer).
    private static func isCardPayment(_ t: Transaction, kinds: [CategoryID: CategoryKind]) -> Bool {
        if t.categoryID == .cardPayment || t.userCategoryID == .cardPayment { return true }
        if t.pfcPrimary?.uppercased().hasPrefix("LOAN_PAYMENTS") == true { return true }
        return TransferKeywords.isPaymentLike(t)
    }
}

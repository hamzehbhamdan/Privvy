import Foundation

/// Pairs the two legs of a transfer between different linked accounts (spec 7.2).
public enum TransferMatcher {
    /// Returns `[txnID: pairID]`; both legs share one pair id ("pair:<idA>|<idB>", ids sorted).
    ///
    /// Only posted rows that look like transfers are considered: category kind transfer/card payment, a Plaid
    /// primary starting `TRANSFER_` / `LOAN_PAYMENTS`, or (when nothing else classifies the row) payment or
    /// transfer wording in the description. A row the user categorized as a non-transfer is never considered.
    /// Legs must be in different accounts with equal and opposite amounts. The allowed day gap depends on the
    /// accounts: `liabilityDayGap` when either leg is a card/loan, `depositoryDayGap` between two bank accounts
    /// (both 7, the same window `TransferTransit` holds money in flight for), and `maxDayGap` when account kinds are
    /// unknown (`accounts` empty). Closest gap wins; each row joins at most one pair. Account masks are never
    /// used. When `accounts` is non-empty, only accounts counted in net worth take part (hidden ones included),
    /// so a transfer to an excluded account stays unpaired.
    public static func match(_ txns: [Transaction], categories: [Category] = Category.seed,
                             accounts: [Account] = [], maxDayGap: Int = 3,
                             depositoryDayGap: Int = 7, liabilityDayGap: Int = 7) -> [String: String] {
        let candidates = candidateRows(txns, categories: categories, accounts: accounts, includePending: false)
        return pairUp(candidates, accounts: accounts, maxDayGap: maxDayGap,
                      depositoryDayGap: depositoryDayGap, liabilityDayGap: liabilityDayGap).reduce(into: [:]) { out, p in
            let ids = [p.0.id, p.1.id].sorted()
            let pairID = "pair:\(ids[0])|\(ids[1])"
            out[p.0.id] = pairID
            out[p.1.id] = pairID
        }
    }

    /// Pairs involving at least one pending row, among transfer-like rows not already in `matched`
    /// (a `match` result). Same rules as `match`. Used to see money in flight; never stored on rows.
    /// Returns `(firstID, secondID)` tuples with the outflow leg first.
    public static func matchPending(_ txns: [Transaction], matched: [String: String] = [:],
                                    categories: [Category] = Category.seed, accounts: [Account] = [],
                                    maxDayGap: Int = 3, depositoryDayGap: Int = 7,
                                    liabilityDayGap: Int = 7) -> [(String, String)] {
        let candidates = candidateRows(txns, categories: categories, accounts: accounts, includePending: true)
            .filter { matched[$0.id] == nil }
        return pairUp(candidates, accounts: accounts, maxDayGap: maxDayGap,
                      depositoryDayGap: depositoryDayGap, liabilityDayGap: liabilityDayGap)
            .filter { $0.0.pending || $0.1.pending }
            .map { ($0.0.id, $0.1.id) }
    }

    /// Whether a row looks like one leg of a transfer or card payment (see `match`).
    public static func isTransferLike(_ t: Transaction, categories: [Category] = Category.seed) -> Bool {
        isTransferLike(t, kinds: Dictionary(categories.map { ($0.id, $0.kind) }, uniquingKeysWith: { a, _ in a }))
    }

    static func isTransferLike(_ t: Transaction, kinds: [CategoryID: CategoryKind]) -> Bool {
        if let user = t.userCategoryID { return kinds[user] == .transfer }
        if let id = t.categoryID, kinds[id] == .transfer { return true }
        if let p = t.pfcPrimary?.uppercased(), p.hasPrefix("TRANSFER_") || p.hasPrefix("LOAN_PAYMENTS") { return true }
        // Description wording only decides rows nothing else classified (typically imported statement rows).
        let unclassified = t.categoryID == nil || t.categoryID == .uncategorized || t.categoryID == .other
        return unclassified && TransferKeywords.isTransferLike(t)
    }

    private static func candidateRows(_ txns: [Transaction], categories: [Category], accounts: [Account],
                                      includePending: Bool) -> [Transaction] {
        let kinds = Dictionary(categories.map { ($0.id, $0.kind) }, uniquingKeysWith: { a, _ in a })
        let eligibleAccounts: Set<String>? = accounts.isEmpty ? nil :
            Set(accounts.filter(\.includeInNetWorth).map(\.id))
        return txns.filter { t in
            guard includePending || !t.pending, t.amountCents != 0 else { return false }
            if let eligibleAccounts, !eligibleAccounts.contains(t.accountID) { return false }
            return isTransferLike(t, kinds: kinds)
        }
    }

    /// Greedy closest-gap-first pairing; returns (outflow leg, inflow leg).
    private static func pairUp(_ candidates: [Transaction], accounts: [Account], maxDayGap: Int,
                               depositoryDayGap: Int, liabilityDayGap: Int) -> [(Transaction, Transaction)] {
        let liability: Set<String>? = accounts.isEmpty ? nil : Set(accounts.filter { $0.kind.isLiability }.map(\.id))
        func allowedGap(_ a: String, _ b: String) -> Int {
            guard let liability else { return maxDayGap }
            return liability.contains(a) || liability.contains(b) ? liabilityDayGap : depositoryDayGap
        }

        // Bucket by absolute amount so only plausible pairs are compared.
        var buckets: [Cents: [Transaction]] = [:]
        for t in candidates { buckets[abs(t.amountCents), default: []].append(t) }

        struct Edge { var gap: Int; var a: Transaction; var b: Transaction }
        var edges: [Edge] = []
        for (_, group) in buckets {
            let outs = group.filter { $0.amountCents > 0 }
            let ins = group.filter { $0.amountCents < 0 }
            for o in outs {
                for i in ins where i.accountID != o.accountID {
                    let gap = abs(o.day.days(since: i.day))
                    if gap <= allowedGap(o.accountID, i.accountID) { edges.append(Edge(gap: gap, a: o, b: i)) }
                }
            }
        }
        edges.sort { l, r in
            if l.gap != r.gap { return l.gap < r.gap }
            return (l.a.day, l.a.id, l.b.id) < (r.a.day, r.a.id, r.b.id)
        }

        var used: Set<String> = []
        var result: [(Transaction, Transaction)] = []
        for e in edges where !used.contains(e.a.id) && !used.contains(e.b.id) {
            used.insert(e.a.id); used.insert(e.b.id)
            result.append((e.a, e.b))
        }
        return result
    }
}

/// Flags pending rows that look like the same charge posted twice (spec 7.2).
public enum DuplicateDetector {
    /// Ids of pending rows sharing normalized merchant, amount and day with another pending row.
    public static func possibleDuplicates(_ txns: [Transaction]) -> Set<String> {
        struct Key: Hashable { var merchant: String; var cents: Cents; var day: DayKey }
        var groups: [Key: [String]] = [:]
        for t in txns where t.pending {
            groups[Key(merchant: MerchantNormalizer.normalize(t), cents: t.amountCents, day: t.day), default: []].append(t.id)
        }
        return Set(groups.values.filter { $0.count >= 2 }.flatMap { $0 })
    }
}

import Foundation

/// Pairs the two legs of a transfer between different linked accounts (spec 7.2).
public enum TransferMatcher {
    /// Returns `[txnID: pairID]`; both legs share one pair id ("pair:<idA>|<idB>", ids sorted).
    ///
    /// Only posted rows whose category kind is transfer/card payment, or whose Plaid primary starts with
    /// `TRANSFER_` / `LOAN_PAYMENTS`, are considered. Legs must be in different accounts with equal and
    /// opposite amounts within `maxDayGap` days. Closest day gap wins; each row joins at most one pair.
    /// Account masks are never used. When `accounts` is non-empty, only counted accounts
    /// (includeInNetWorth, not hidden) take part, so a transfer to an excluded account stays unpaired.
    public static func match(_ txns: [Transaction], categories: [Category] = Category.seed,
                             accounts: [Account] = [], maxDayGap: Int = 3) -> [String: String] {
        let kinds = Dictionary(categories.map { ($0.id, $0.kind) }, uniquingKeysWith: { a, _ in a })
        let eligibleAccounts: Set<String>? = accounts.isEmpty ? nil :
            Set(accounts.filter { $0.includeInNetWorth && !$0.isHidden }.map(\.id))

        let candidates = txns.filter { t in
            guard !t.pending, t.amountCents != 0 else { return false }
            if let eligibleAccounts, !eligibleAccounts.contains(t.accountID) { return false }
            return isTransferLike(t, kinds: kinds)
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
                    if gap <= maxDayGap { edges.append(Edge(gap: gap, a: o, b: i)) }
                }
            }
        }
        edges.sort { l, r in
            if l.gap != r.gap { return l.gap < r.gap }
            return (l.a.day, l.a.id, l.b.id) < (r.a.day, r.a.id, r.b.id)
        }

        var used: Set<String> = []
        var result: [String: String] = [:]
        for e in edges where !used.contains(e.a.id) && !used.contains(e.b.id) {
            used.insert(e.a.id); used.insert(e.b.id)
            let ids = [e.a.id, e.b.id].sorted()
            let pairID = "pair:\(ids[0])|\(ids[1])"
            result[e.a.id] = pairID
            result[e.b.id] = pairID
        }
        return result
    }

    private static func isTransferLike(_ t: Transaction, kinds: [CategoryID: CategoryKind]) -> Bool {
        if let id = t.categoryID ?? t.userCategoryID, kinds[id] == .transfer { return true }
        if let p = t.pfcPrimary?.uppercased(), p.hasPrefix("TRANSFER_") || p.hasPrefix("LOAN_PAYMENTS") { return true }
        return false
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

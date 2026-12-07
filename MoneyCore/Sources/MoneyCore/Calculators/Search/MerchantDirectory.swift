import Foundation

/// One merchant across all of its transactions.
public struct MerchantSummary: Identifiable, Hashable, Sendable {
    /// Normalized merchant key (`MerchantNormalizer`).
    public var id: String
    /// The display name seen most often.
    public var name: String
    public var count: Int
    /// Net spending (refunds subtract).
    public var spendingCents: Cents
    /// Income received from this payer, positive.
    public var incomeCents: Cents
    public var firstDay: DayKey
    public var lastDay: DayKey
    /// The category most of its rows land in.
    public var categoryID: CategoryID
    /// Where that category came from on the latest row.
    public var categorySource: CategorySource

    /// Median absolute amount, for "usually $12".
    public var typicalCents: Cents
}

/// Monthly spending at one merchant.
public struct MerchantMonth: Hashable, Sendable {
    public var month: MonthKey
    public var spendingCents: Cents
    public var count: Int
}

public enum MerchantDirectory {
    /// Every merchant in `rows` except transfers and card payments, biggest spending first, then most recent.
    public static func build(rows: [ClassifiedTransaction]) -> [MerchantSummary] {
        struct Acc {
            var names: [String: Int] = [:]
            var count = 0, spending: Cents = 0, income: Cents = 0
            var first = DayKey(raw: 99_991_231), last = DayKey(raw: 0)
            var cats: [CategoryID: Int] = [:]
            var latestSource: CategorySource = .none
            var amounts: [Cents] = []

            mutating func add(_ r: ClassifiedTransaction) {
                names[r.txn.displayMerchant, default: 0] += 1
                count += 1
                if r.flow == .spending { spending += r.txn.amountCents } else { income -= r.txn.amountCents }
                first = min(first, r.txn.day)
                if r.txn.day >= last { last = r.txn.day; latestSource = r.txn.categorySource }
                cats[r.categoryID, default: 0] += 1
                amounts.append(abs(r.txn.amountCents))
            }
        }
        var acc: [String: Acc] = [:]
        for r in rows where r.flow == .spending || r.flow == .income {
            let key = MerchantNormalizer.normalize(r.txn)
            guard !key.isEmpty else { continue }
            acc[key, default: Acc()].add(r)
        }
        return acc.map { key, a in
            let name = a.names.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? key
            let cat = a.cats.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? .uncategorized
            let sorted = a.amounts.sorted()
            return MerchantSummary(id: key, name: name, count: a.count, spendingCents: a.spending, incomeCents: a.income,
                                   firstDay: a.first, lastDay: a.last, categoryID: cat, categorySource: a.latestSource,
                                   typicalCents: sorted[sorted.count / 2])
        }
        .sorted { ($0.spendingCents + $0.incomeCents, $0.lastDay, $1.id) > ($1.spendingCents + $1.incomeCents, $1.lastDay, $0.id) }
    }

    /// Merchants whose name or key contains every typed word.
    public static func search(_ merchants: [MerchantSummary], text: String) -> [MerchantSummary] {
        let words = TransactionQuery(text: text).words
        guard !words.isEmpty else { return merchants }
        return merchants.filter { m in
            let hay = "\(m.name) \(m.id)".lowercased().replacingOccurrences(of: "'", with: "")
            return words.allSatisfy { hay.contains($0) }
        }
    }

    /// Rows for one merchant, newest first.
    public static func rows(for merchant: String, in rows: [ClassifiedTransaction]) -> [ClassifiedTransaction] {
        rows.filter { MerchantNormalizer.normalize($0.txn) == merchant }
            .sorted { ($0.txn.day, $0.txn.id) > ($1.txn.day, $1.txn.id) }
    }

    /// Spending per month for the last `months` months ending at `today`'s month, oldest first. Empty months are zero.
    public static func monthly(for merchant: String, in rows: [ClassifiedTransaction], today: DayKey, months: Int = 12) -> [MerchantMonth] {
        let keys = (0..<months).reversed().map { today.monthKey.adding(months: -$0) }
        var totals: [MonthKey: (Cents, Int)] = [:]
        for r in rows where r.flow == .spending && MerchantNormalizer.normalize(r.txn) == merchant {
            let m = r.txn.day.monthKey
            let cur = totals[m] ?? (0, 0)
            totals[m] = (cur.0 + r.txn.amountCents, cur.1 + 1)
        }
        return keys.map { MerchantMonth(month: $0, spendingCents: totals[$0]?.0 ?? 0, count: totals[$0]?.1 ?? 0) }
    }
}

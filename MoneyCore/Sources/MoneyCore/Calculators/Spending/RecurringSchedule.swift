import Foundation

/// A projected charge from a recurring stream.
public struct UpcomingCharge: Sendable, Hashable {
    public var stream: RecurringStream
    public var day: DayKey
    public var cents: Cents
}

/// Whether an expected charge has landed.
public enum ChargeState: String, Sendable {
    case paid, upcoming, overdue
}

/// One expected charge of a stream within a month, and the matching transaction if it was paid.
public struct StreamMonthStatus: Sendable {
    public var stream: RecurringStream
    public var expectedDay: DayKey
    public var paid: Transaction?
    public var state: ChargeState
}

/// Projects recurring streams forward and checks them against what was actually charged.
public enum RecurringSchedule {
    /// Active outflow charges expected in `today ... today + days`, from each stream's next due day on, in date order.
    public static func upcoming(_ streams: [RecurringStream], from today: DayKey, days: Int) -> [UpcomingCharge] {
        let end = today.adding(days: days)
        var out: [UpcomingCharge] = []
        for s in streams where s.isActive && s.direction == .outflow {
            guard let next = s.nextDay else { continue }
            var m = max(today, next).monthKey
            while m.firstDay <= end {
                for d in expectedDays(of: s, in: m) where d >= today && d >= next && d <= end {
                    out.append(UpcomingCharge(stream: s, day: d, cents: s.typicalCents))
                }
                m = m.adding(months: 1)
            }
        }
        return out.sorted { ($0.day, $0.stream.id) < ($1.day, $1.stream.id) }
    }

    /// Expected charges of active outflow streams in `month`, each with its payment if one was found.
    ///
    /// A payment is one of the stream's own charges (its `transactionIDs`, or failing that a same-merchant row within
    /// 25% of the usual amount), given to the due day it's closest to, within half a period. So a charge that comes a
    /// few days early or late still pays that due day. An unpaid due day is late once its grace days have passed.
    /// Nothing is expected before the stream's first charge.
    public static func monthStatus(_ streams: [RecurringStream], month: MonthKey, transactions: [Transaction],
                                   today: DayKey) -> [StreamMonthStatus] {
        let outflows = transactions.filter { $0.amountCents > 0 }
        let byID = Dictionary(outflows.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.pending ? b : a })
        var byMerchant: [String: [Transaction]] = [:]
        for t in outflows { byMerchant[MerchantNormalizer.normalize(t), default: []].append(t) }

        var used: Set<String> = []
        var out: [StreamMonthStatus] = []
        for s in streams where s.isActive && s.direction == .outflow {
            let days = expectedDays(of: s, in: month)
            guard !days.isEmpty else { continue }
            let half = max(BillResolver.window(s.cadence), s.cadence.approxDays / 2)
            let from = days[0].adding(days: -half), through = days[days.count - 1].adding(days: half)

            var pool: [Transaction]
            if !s.transactionIDs.isEmpty {
                // `BillResolver` has already added rows that posted after Plaid last grouped the stream.
                pool = s.transactionIDs.compactMap { byID[$0] }
            } else {
                let key = s.id.hasPrefix("local:") ? String(s.id.dropFirst(6)) : MerchantNormalizer.normalize(s.merchant)
                pool = (byMerchant[key] ?? byMerchant[MerchantNormalizer.normalize(s.merchant)] ?? []).filter { close($0, to: s) }
            }
            // A pending row and the posted row that replaced it are one charge.
            let replaced = Set(pool.compactMap { $0.pending ? nil : $0.pendingTransactionID })
            let candidates = pool.filter { $0.day >= from && $0.day <= through && !replaced.contains($0.id) && !used.contains($0.id) }

            // Each charge goes to its closest due day (in this month or just outside it).
            let neighbors = expectedDays(of: s, in: month.adding(months: -1)) + days + expectedDays(of: s, in: month.adding(months: 1))
            var paid: [DayKey: Transaction] = [:]
            for t in candidates.sorted(by: { ($0.day, $0.id) < ($1.day, $1.id) }) {
                guard let due = neighbors.filter({ abs(t.day.days(since: $0)) <= half && paid[$0] == nil })
                    .min(by: { (abs(t.day.days(since: $0)), $0) < (abs(t.day.days(since: $1)), $1) }),
                      days.contains(due) else { continue }
                paid[due] = t
                used.insert(t.id)
            }
            let grace = BillResolver.grace(s.cadence)
            for day in days {
                let match = paid[day]
                let state: ChargeState = match != nil ? .paid : (day.adding(days: grace) < today ? .overdue : .upcoming)
                out.append(StreamMonthStatus(stream: s, expectedDay: day, paid: match, state: state))
            }
        }
        return out.sorted { ($0.expectedDay, $0.stream.id) < ($1.expectedDay, $1.stream.id) }
    }

    private static func close(_ t: Transaction, to s: RecurringStream) -> Bool {
        let band = max(Cents(500), Int64(Double(s.typicalCents) * (s.amountVaries ? 0.6 : 0.25)))
        return s.typicalCents == 0 || abs(t.amountCents - s.typicalCents) <= band
    }

    /// Days within `month` on which the stream is expected to charge, from its first charge on.
    public static func expectedDays(of s: RecurringStream, in month: MonthKey) -> [DayKey] {
        let ref = s.nextDay ?? s.lastDay
        let doms = s.daysOfMonth.isEmpty ? [ref.day] : s.daysOfMonth
        func on(_ days: [Int]) -> [DayKey] {
            Array(Set(days.map { DayKey(month.year, month.month, min(max($0, 1), month.daysInMonth)) })).sorted()
        }
        var days: [DayKey]
        switch s.cadence {
        case .weekly, .biweekly:
            let step = s.cadence.approxDays
            days = month.firstDay.daysInRange(to: month.lastDay).filter { ($0.days(since: ref) % step + step) % step == 0 }
        case .semimonthly:
            days = on(s.daysOfMonth.count >= 2 ? s.daysOfMonth : [ref.day, ref.day <= 15 ? ref.day + 15 : ref.day - 15])
        case .yearly:
            days = ref.month == month.month ? on(doms) : []
        case .quarterly:
            let diff = (month.year * 12 + month.month) - (ref.year * 12 + ref.month)
            days = (diff % 3 + 3) % 3 == 0 ? on(doms) : []
        case .monthly:
            days = on(doms)
        case .unknown:
            days = []
        }
        if let first = s.firstDay {
            let start = first.adding(days: -BillResolver.window(s.cadence))
            days = days.filter { $0 >= start }
        }
        return days
    }

}

private extension DayKey {
    func daysInRange(to end: DayKey) -> [DayKey] { DayRange(self, end).days }
}

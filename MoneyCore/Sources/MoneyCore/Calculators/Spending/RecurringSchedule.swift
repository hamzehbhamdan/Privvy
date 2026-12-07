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
    /// Active outflow charges expected in `today ... today + days`, in date order.
    public static func upcoming(_ streams: [RecurringStream], from today: DayKey, days: Int) -> [UpcomingCharge] {
        let end = today.adding(days: days)
        var out: [UpcomingCharge] = []
        for s in streams where s.isActive && s.direction == .outflow {
            guard let first = s.nextDay else { continue }
            var k = 0
            while k < 400 {
                let d = occurrence(of: s, from: first, index: k)
                k += 1
                if d > end { break }
                if d >= today { out.append(UpcomingCharge(stream: s, day: d, cents: s.typicalCents)) }
            }
        }
        return out.sorted { ($0.day, $0.stream.id) < ($1.day, $1.stream.id) }
    }

    /// Expected charges of active outflow streams in `month`, each with its payment if one was found:
    /// a same-merchant outflow within +/-5 days of the expected day and within 25% of the typical amount.
    public static func monthStatus(_ streams: [RecurringStream], month: MonthKey, transactions: [Transaction],
                                   today: DayKey) -> [StreamMonthStatus] {
        let outflows = transactions.filter { $0.amountCents > 0 }
        var byMerchant: [String: [Transaction]] = [:]
        for t in outflows { byMerchant[MerchantNormalizer.normalize(t), default: []].append(t) }

        var used: Set<String> = []
        var out: [StreamMonthStatus] = []
        for s in streams where s.isActive && s.direction == .outflow {
            let key = s.id.hasPrefix("local:") ? String(s.id.dropFirst(6)) : MerchantNormalizer.normalize(s.merchant)
            let pool = byMerchant[key] ?? byMerchant[MerchantNormalizer.normalize(s.merchant)] ?? []
            for day in expectedDays(of: s, in: month) {
                let tol = Int64(Double(s.typicalCents) * 0.25)
                let match = pool
                    .filter { !used.contains($0.id) && abs($0.day.days(since: day)) <= 5
                        && abs($0.amountCents - s.typicalCents) <= tol }
                    .min { (abs($0.day.days(since: day)), $0.id) < (abs($1.day.days(since: day)), $1.id) }
                if let match { used.insert(match.id) }
                let state: ChargeState = match != nil ? .paid : (day.adding(days: 5) < today ? .overdue : .upcoming)
                out.append(StreamMonthStatus(stream: s, expectedDay: day, paid: match, state: state))
            }
        }
        return out.sorted { ($0.expectedDay, $0.stream.id) < ($1.expectedDay, $1.stream.id) }
    }

    /// Days within `month` on which the stream is expected to charge.
    public static func expectedDays(of s: RecurringStream, in month: MonthKey) -> [DayKey] {
        let ref = s.nextDay ?? s.lastDay
        switch s.cadence {
        case .weekly, .biweekly:
            let step = s.cadence.approxDays
            return month.firstDay.daysInRange(to: month.lastDay).filter { ($0.days(since: ref) % step + step) % step == 0 }
        case .yearly:
            guard ref.month == month.month else { return [] }
            return [DayKey(month.year, month.month, min(ref.day, month.daysInMonth))]
        case .quarterly:
            let diff = (month.year * 12 + month.month) - (ref.year * 12 + ref.month)
            guard (diff % 3 + 3) % 3 == 0 else { return [] }
            return [DayKey(month.year, month.month, min(ref.day, month.daysInMonth))]
        default:
            return [DayKey(month.year, month.month, min(ref.day, month.daysInMonth))]
        }
    }

    private static func occurrence(of s: RecurringStream, from first: DayKey, index k: Int) -> DayKey {
        switch s.cadence {
        case .weekly: return first.adding(days: 7 * k)
        case .biweekly: return first.adding(days: 14 * k)
        case .yearly: return first.addingMonths(12 * k)
        case .quarterly: return first.addingMonths(3 * k)
        case .semimonthly: return first.adding(days: 15 * k)
        default: return first.addingMonths(k)
        }
    }
}

private extension DayKey {
    func daysInRange(to end: DayKey) -> [DayKey] { DayRange(self, end).days }
}

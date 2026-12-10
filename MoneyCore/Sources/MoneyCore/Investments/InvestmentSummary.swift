import Foundation

/// The Investments screen's totals and return, in one place so the screen and the `finances` CLI show the same numbers.
public enum InvestmentSummary {
    /// The accounts the screen lists, with their holdings: visible investment accounts, by name.
    public static func shownAccounts(_ ledger: Ledger) -> [Account] {
        ledger.accounts.filter { $0.kind == .investment && !$0.isHidden }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The accounts the headline, the change and the chart count: investment accounts included in net worth.
    public static func countedAccounts(_ ledger: Ledger) -> [Account] {
        ledger.accounts.filter { $0.kind == .investment && $0.includeInNetWorth }
    }

    /// One account's value: its reported balance, falling back to the sum of its holdings.
    public static func total(_ account: Account, in ledger: Ledger) -> Cents {
        account.currentCents ?? ledger.holdings.filter { $0.accountID == account.id }.reduce(0) { $0 + $1.valueCents }
    }

    /// "Total invested": the value of every counted investment account.
    public static func totalCents(_ ledger: Ledger) -> Cents {
        countedAccounts(ledger).reduce(Cents(0)) { $0 + total($1, in: ledger) }
    }

    /// The last day with a read or rebuilt value, when the newest values have only been carried forward for more
    /// than a week (an imported statement, or syncs that stopped). Nil when the values are current.
    public static func latestValueDay(_ days: [NetWorthDay]) -> DayKey? {
        guard let latest = days.last(where: { $0.investmentsCents != nil }),
              let known = days.last(where: { $0.investmentsCents != nil && $0.investmentsSource != .carried }),
              latest.day.days(since: known.day) > 7 else { return nil }
        return known.day
    }

    /// Return since the first value of the series (0.05 = +5%). Days after `asOf` have no return, so the line stops
    /// where the latest real value is.
    public static func returns(days: [DayKey], growth: [Double?], asOf: DayKey?) -> [Double?] {
        InvestmentReturns.returns(zip(days, growth).map { day, g in asOf.map { day > $0 } == true ? nil : g })
    }

    /// The return over `range` as the Value over time card ends it (0.05 = +5%), or nil without at least two readings.
    public static func returnOverRange(_ days: [NetWorthDay], range: NetWorthRange, today: DayKey) -> Double? {
        let start = range.startDay(today: today)
        let points = days.filter { d in
            d.investmentsCents != nil && d.day <= today && (start.map { d.day >= $0 } ?? true)
        }
        let series = returns(days: points.map(\.day), growth: points.map(\.investmentsGrowth), asOf: latestValueDay(days))
        guard series.compactMap({ $0 }).count >= 2 else { return nil }
        return series.last(where: { $0 != nil }) ?? nil
    }
}

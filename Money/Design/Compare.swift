import MoneyCore
import SwiftUI

/// Which earlier period a card compares with: 1...12 months back, or 0 for the 12-month average.
/// Shared by Spending and Budget so the choice follows you between them.
enum Compare {
    static let storageKey = "compare.monthsBack"
    static let average = 0

    static func label(_ back: Int, from month: MonthKey) -> String {
        back == average ? "12-mo average" : monthName(month.adding(months: -back))
    }

    /// "November", or "November 2025" when it's not this year.
    static func monthName(_ m: MonthKey) -> String {
        let full = Fmt.month(m)
        return m.year == DayKey.today().year ? (full.components(separatedBy: " ").first ?? full) : full
    }

    /// Phrase for sentences: "this point in November", "this point on average".
    static func phrase(_ back: Int, from month: MonthKey) -> String {
        back == average ? "your 12-month average at this point" : "this point in \(label(back, from: month))"
    }

    /// Running spending total by day for the compared period, `days` long (a shorter month carries its last value).
    static func cumulative(_ summary: SpendingSummary, back: Int, from month: MonthKey, days: Int) -> [Cents] {
        func curve(_ m: MonthKey) -> [Cents] {
            let c = summary.cumulativeSpending(month: m, throughDay: m.daysInMonth)
            guard let last = c.last else { return [] }
            return (0..<days).map { $0 < c.count ? c[$0] : last }
        }
        guard back == average else { return curve(month.adding(months: -back)) }
        let curves = (1...12).map { curve(month.adding(months: -$0)) }.filter { ($0.last ?? 0) > 0 }
        guard !curves.isEmpty else { return [] }
        return (0..<days).map { d in curves.reduce(Cents(0)) { $0 + $1[d] } / Cents(curves.count) }
    }

    /// Budget-counted spending from day 1 through `day` of the compared period (the average over months with data).
    static func spent(_ summary: SpendingSummary, back: Int, from month: MonthKey, throughDay day: Int) -> Cents {
        func total(_ m: MonthKey) -> Cents {
            let end = DayKey(m.year, m.month, min(day, m.daysInMonth))
            return summary.spendingByCategory(range: DayRange(m.firstDay, end), budgetOnly: true).values.reduce(0, +)
        }
        guard back == average else { return total(month.adding(months: -back)) }
        let totals = (1...12).map { total(month.adding(months: -$0)) }.filter { $0 > 0 }
        return totals.isEmpty ? 0 : totals.reduce(0, +) / Cents(totals.count)
    }
}

/// A compact "vs November ▾" menu for a card's trailing slot.
struct CompareMenu: View {
    @Binding var back: Int
    let month: MonthKey

    var body: some View {
        #if os(macOS)
        // A native pop-up button: the Mac flattens a custom menu label and drops its pill.
        Picker("Compare with", selection: $back) {
            ForEach(1...12, id: \.self) { n in Text("vs \(Compare.label(n, from: month))").tag(n) }
            Divider()
            Text("vs 12-month average").tag(Compare.average)
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
        .accessibilityLabel("Compare with \(Compare.label(back, from: month))")
        #else
        Menu {
            Picker("Compare with", selection: $back) {
                ForEach(1...12, id: \.self) { n in Text(Compare.label(n, from: month)).tag(n) }
                Divider()
                Text("12-month average").tag(Compare.average)
            }
        } label: {
            HStack(spacing: 4) {
                Text("vs \(Compare.label(back, from: month))").lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Theme.fill, in: .capsule)
            .foregroundStyle(Theme.ink)
        }
        .accessibilityLabel("Compare with \(Compare.label(back, from: month))")
        #endif
    }
}

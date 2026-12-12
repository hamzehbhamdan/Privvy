import Charts
import MoneyCore
import SwiftUI

/// Chart point. Doubles are for drawing only; money stays in cents everywhere else.
struct ChartPoint: Identifiable, Hashable {
    var id: Date { date }
    let date: Date
    let value: Double
}

/// The label shown while a finger rests on a chart: the x value, then each line's value.
struct ChartReadout: View {
    struct Row: Identifiable {
        var id: String { label }
        let label: String
        let value: Double
        let color: Color
    }

    let title: String
    let rows: [Row]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.muted)
            ForEach(rows) { r in
                HStack(spacing: 6) {
                    Circle().fill(r.color).frame(width: 7, height: 7)
                    if !r.label.isEmpty { Text(r.label).foregroundStyle(Theme.muted) }
                    Text(Fmt.money(Cents((r.value * 100).rounded()), cents: false)).foregroundStyle(Theme.ink).monospacedDigit()
                }
                .font(.system(size: 12.5, weight: .medium))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(Theme.card, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
        .shadow(color: Theme.ink.opacity(0.08), radius: 6, y: 2)
    }
}

/// Snaps a raw selected date to the nearest date that has a point.
func nearestDate(_ target: Date, in dates: [Date]) -> Date? {
    dates.min { abs($0.timeIntervalSince(target)) < abs($1.timeIntervalSince(target)) }
}

extension Date.FormatStyle {
    /// "Jan 10, 2026" in UTC. Days (net worth, balances, chart points) are stored at midnight UTC, so they're labelled
    /// in UTC to show the right day.
    static let utcDay: Date.FormatStyle = {
        var f = Date.FormatStyle.dateTime.month(.abbreviated).day().year()
        f.timeZone = .gmt
        return f
    }()
}

/// Area + line chart used for net worth and cumulative spending. Touch and drag to read values.
struct TrendChart: View {
    struct Series: Identifiable {
        let id: String
        let points: [ChartPoint]
        let color: Color
        var dashed = false
        var area = false
        /// Name in the readout. Series with the same label (one line drawn in pieces) show one value.
        var label = ""
    }

    let series: [Series]
    var reference: (value: Double, label: String)? = nil
    var height: CGFloat = 200
    /// Scale the y axis to the values, filled areas included (balances). Off keeps a filled area's axis at zero
    /// (spending so far against a plan).
    var fitToData = false
    var xFormat: Date.FormatStyle = .dateTime.month(.abbreviated).day()
    /// Date format in the readout.
    var readoutFormat: Date.FormatStyle = .dateTime.month(.abbreviated).day()
    /// Name for VoiceOver ("Net worth"). Defaults to the main series' label.
    var title: String? = nil
    @State private var selected: Date?

    /// One sentence for VoiceOver: what the chart shows, where it ends, and how far it moved.
    /// The main series is the last one drawn; pieces of one line share a label.
    private var summary: String {
        let name = title ?? series.last(where: { !$0.label.isEmpty })?.label ?? "Chart"
        let label = series.last?.label ?? ""
        let pts = series.filter { $0.label == label }.flatMap(\.points).sorted { $0.date < $1.date }
        guard let first = pts.first, let last = pts.last, pts.count > 1 else {
            return pts.last.map { "\(name), \(Self.money($0.value))" } ?? "\(name), no data"
        }
        let delta = last.value - first.value
        let move = delta == 0 ? "no change" : "\(delta > 0 ? "up" : "down") \(Self.money(abs(delta)))"
        return "\(name), now \(Self.money(last.value)), \(move) over the period shown"
    }

    private static func money(_ dollars: Double) -> String { Fmt.money(Cents((dollars * 100).rounded()), cents: false) }

    /// Values at a date: one per label, from the first series that has a point there.
    private func readout(at date: Date) -> [ChartReadout.Row] {
        var seen = Set<String>(), rows: [ChartReadout.Row] = []
        for s in series where !seen.contains(s.label) {
            guard let p = s.points.first(where: { $0.date == date }) else { continue }
            seen.insert(s.label)
            rows.append(.init(label: s.label, value: p.value, color: s.color == Theme.faint ? Theme.muted : s.color))
        }
        // Series are drawn oldest first (the comparison sits underneath); read newest first.
        return rows.reversed()
    }

    /// With a filled series, the y range the values need, padded a little. Areas fill down to its bottom instead of
    /// to zero: an area down to zero pulls the axis to $0 and flattens a week's move on a six-figure balance.
    private var areaDomain: ClosedRange<Double>? {
        guard fitToData, series.contains(where: \.area) else { return nil }
        var values = series.flatMap { $0.points.map(\.value) }
        if let reference { values.append(reference.value) }
        guard let lo = values.min(), let hi = values.max() else { return nil }
        let pad = max((hi - lo) * 0.15, abs(hi) * 0.01, 1)
        return (lo >= 0 ? max(0, lo - pad) : lo - pad)...(hi + pad)
    }

    var body: some View {
        let snapped = selected.flatMap { nearestDate($0, in: series.flatMap { $0.points.map(\.date) }) }
        let domain = areaDomain
        let values = series.flatMap { $0.points.map(\.value) }
        let span = domain.map { $0.upperBound - $0.lowerBound } ?? ((values.max() ?? 0) - (values.min() ?? 0))
        let chart = Chart {
            ForEach(series) { s in
                ForEach(s.points) { p in
                    if s.area {
                        AreaMark(x: .value("Day", p.date), yStart: .value("Base", domain?.lowerBound ?? 0),
                                 yEnd: .value("Value", p.value))
                            .foregroundStyle(s.color.opacity(0.10))
                            .interpolationMethod(.monotone)
                    }
                    LineMark(x: .value("Day", p.date), y: .value("Value", p.value), series: .value("Series", s.id))
                        .foregroundStyle(s.color)
                        .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round, dash: s.dashed ? [4, 4] : []))
                        .interpolationMethod(.monotone)
                }
                // Only the end of the whole line: a line drawn in solid and dashed pieces would otherwise get a dot at each switch.
                if s.id == series.last?.id, let last = s.points.last {
                    PointMark(x: .value("Day", last.date), y: .value("Value", last.value))
                        .foregroundStyle(s.color)
                        .symbolSize(40)
                }
            }
            if let reference {
                RuleMark(y: .value(reference.label, reference.value))
                    .foregroundStyle(Theme.amber)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 5]))
                    .annotation(position: .top, alignment: .leading) {
                        Text(reference.label).font(.system(size: 10.5)).foregroundStyle(Theme.amber)
                    }
            }
            // Drawn last so the readout sits above every line.
            if let snapped {
                RuleMark(x: .value("Selected", snapped))
                    .foregroundStyle(Theme.muted.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(position: .top, spacing: 4,
                                overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        ChartReadout(title: snapped.formatted(readoutFormat), rows: readout(at: snapped))
                    }
                ForEach(readout(at: snapped)) { r in
                    PointMark(x: .value("Day", snapped), y: .value("Value", r.value))
                        .foregroundStyle(r.color).symbolSize(55)
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                AxisGridLine().foregroundStyle(Theme.line)
                AxisValueLabel {
                    if let d = v.as(Double.self) { Text(compactDollars(d, span: span)).font(.system(size: 10.5)).foregroundStyle(Theme.muted) }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisValueLabel(format: xFormat).font(.system(size: 10.5)).foregroundStyle(Theme.muted)
            }
        }
        .chartXSelection(value: $selected)
        .accessibilityLabel(summary)
        .frame(height: height)
        if let domain {
            chart.chartYScale(domain: domain)
        } else {
            chart.chartYScale(domain: .automatic(includesZero: false))
        }
    }
}

/// Monthly totals over time as lines, one per series (income, spending). Time on the x axis reads as a line.
/// Pass complete months only: a month in progress would read as a sudden drop.
struct MonthlyLineChart: View {
    struct Point: Identifiable {
        var id: String { "\(month.timeIntervalSince1970)-\(kind)" }
        let month: Date
        let kind: String
        let value: Double
    }

    let points: [Point]
    var height: CGFloat = 210
    /// Fill under the line when there is a single series.
    var area = false
    /// Name for VoiceOver.
    var title = "Monthly totals"
    static let colors: KeyValuePairs<String, Color> = ["Income": Theme.accent, "Spending": Theme.spend]
    @State private var selected: Date?

    private func color(_ kind: String) -> Color { kind == "Income" ? Theme.accent : Theme.spend }

    /// "Income and spending, latest month Nov 2026: Income $5,200, Spending $3,100".
    private var summary: String {
        guard let latest = points.map(\.month).max() else { return "\(title), no data" }
        let kinds = points.reduce(into: [String]()) { if !$0.contains($1.kind) { $0.append($1.kind) } }
        let values = kinds.compactMap { k in
            points.first { $0.kind == k && $0.month == latest }.map {
                "\(k) \(Fmt.money(Cents(($0.value * 100).rounded()), cents: false))"
            }
        }
        return "\(title), latest month \(latest.formatted(.dateTime.month(.abbreviated).year())): \(values.joined(separator: ", "))"
    }

    var body: some View {
        let snapped = selected.flatMap { nearestDate($0, in: points.map(\.month)) }
        let rows = snapped.map { d in
            points.filter { Calendar.current.isDate($0.month, equalTo: d, toGranularity: .month) }
                .map { ChartReadout.Row(label: points.contains { $0.kind != points.first?.kind } ? $0.kind : "", value: $0.value, color: color($0.kind)) }
        } ?? []
        Chart {
            ForEach(points) { p in
            if area {
                AreaMark(x: .value("Month", p.month, unit: .month), y: .value("Amount", p.value))
                    .foregroundStyle(Theme.spend.opacity(0.10))
            }
            LineMark(x: .value("Month", p.month, unit: .month), y: .value("Amount", p.value),
                     series: .value("Kind", p.kind))
                .foregroundStyle(by: .value("Kind", p.kind))
                .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            PointMark(x: .value("Month", p.month, unit: .month), y: .value("Amount", p.value))
                .foregroundStyle(by: .value("Kind", p.kind))
                .symbolSize(18)
            }
            if let snapped {
                RuleMark(x: .value("Selected", snapped, unit: .month))
                    .foregroundStyle(Theme.muted.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(position: .top, spacing: 4,
                                overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        ChartReadout(title: snapped.formatted(.dateTime.month(.wide).year()), rows: rows)
                    }
            }
        }
        .chartXSelection(value: $selected)
        .chartForegroundStyleScale(Self.colors)
        .chartLegend(.hidden)
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                AxisGridLine().foregroundStyle(Theme.line)
                AxisValueLabel {
                    if let d = v.as(Double.self) { Text(compactDollars(d)).font(.system(size: 10.5)).foregroundStyle(Theme.muted) }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .month, count: 2)) { _ in
                AxisValueLabel(format: .dateTime.month(.abbreviated)).font(.system(size: 10.5)).foregroundStyle(Theme.muted)
            }
        }
        .accessibilityLabel(summary)
        .frame(height: height)
    }
}

/// Segmented horizontal stack bar (assets mix, allocation).
struct StackBar: View {
    struct Segment: Identifiable {
        let id: String
        let value: Double
        let color: Color
    }

    let segments: [Segment]
    var height: CGFloat = 12

    var body: some View {
        GeometryReader { geo in
            let total = max(segments.map(\.value).reduce(0, +), 1)
            HStack(spacing: 2) {
                ForEach(segments) { s in
                    Rectangle().fill(s.color).frame(width: max(0, (geo.size.width - CGFloat(segments.count - 1) * 2) * s.value / total))
                }
            }
        }
        .frame(height: height)
        .clipShape(.capsule)
        .background(Theme.line, in: .capsule)
    }
}

/// "$1.2K"-style label for chart axes (display only).
/// `span` is the range an axis covers: a narrow one gets a decimal or two so neighbouring labels differ
/// ($66.5K, not $67K twice).
func compactDollars(_ v: Double, span: Double? = nil) -> String {
    let a = abs(v), sign = v < 0 ? "-" : ""
    func digits(_ unit: Double, _ standard: Int) -> Int {
        guard let span, span > 0 else { return standard }
        // About three labels across the span: enough digits of the unit to tell them apart.
        return max(standard, min(2, Int(ceil(log10(unit * 3 / span)))))
    }
    if a >= 1_000_000 { return "\(sign)$\(String(format: "%.\(digits(1_000_000, a >= 10_000_000 ? 0 : 1))f", a / 1_000_000))M" }
    if a >= 1000 { return "\(sign)$\(String(format: "%.\(digits(1000, a >= 10_000 ? 0 : 1))f", a / 1000))K" }
    return "\(sign)$\(Int(a.rounded()))"
}

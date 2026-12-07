import Charts
import SwiftUI

/// Chart point. Doubles are for drawing only; money stays in cents everywhere else.
struct ChartPoint: Identifiable, Hashable {
    var id: Date { date }
    let date: Date
    let value: Double
    var dashed = false
}

/// Area + line chart used for net worth and cumulative spending.
struct TrendChart: View {
    struct Series: Identifiable {
        let id: String
        let points: [ChartPoint]
        let color: Color
        var dashed = false
        var area = false
    }

    let series: [Series]
    var reference: (value: Double, label: String)? = nil
    var height: CGFloat = 200
    var xFormat: Date.FormatStyle = .dateTime.month(.abbreviated).day()

    var body: some View {
        Chart {
            ForEach(series) { s in
                ForEach(s.points) { p in
                    if s.area {
                        AreaMark(x: .value("Day", p.date), y: .value("Value", p.value))
                            .foregroundStyle(s.color.opacity(0.10))
                            .interpolationMethod(.monotone)
                    }
                    LineMark(x: .value("Day", p.date), y: .value("Value", p.value), series: .value("Series", s.id))
                        .foregroundStyle(s.color)
                        .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round, dash: s.dashed ? [4, 4] : []))
                        .interpolationMethod(.monotone)
                }
                if let last = s.points.last {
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
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                AxisGridLine().foregroundStyle(Theme.line)
                AxisValueLabel {
                    if let d = v.as(Double.self) { Text(compactDollars(d)).font(.system(size: 10.5)).foregroundStyle(Theme.muted) }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisValueLabel(format: xFormat).font(.system(size: 10.5)).foregroundStyle(Theme.muted)
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .frame(height: height)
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
    static let colors: KeyValuePairs<String, Color> = ["Income": Theme.accent, "Spending": Theme.spend]

    var body: some View {
        Chart(points) { p in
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
func compactDollars(_ v: Double) -> String {
    let a = abs(v), sign = v < 0 ? "-" : ""
    if a >= 1_000_000 { return "\(sign)$\(String(format: a >= 10_000_000 ? "%.0f" : "%.1f", a / 1_000_000))M" }
    if a >= 1000 { return "\(sign)$\(String(format: a >= 10_000 ? "%.0f" : "%.1f", a / 1000))K" }
    return "\(sign)$\(Int(a.rounded()))"
}

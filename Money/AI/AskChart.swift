import Charts
import Foundation
import FoundationModels
import MoneyCore
import SwiftUI

// MARK: - Tool

struct ShowChartTool: Tool {
    let data: AskData
    let log: AskToolLog
    let name = "showChart"
    let description = "Shows the user a chart of spending, income, net worth or investments. Use when they ask to see, chart, compare or track something."

    @Generable
    struct Arguments {
        @Guide(description: "What to chart", .anyOf(["spending", "income", "net worth", "investments"]))
        var subject: String
        @Guide(description: "Split by", .anyOf(["month", "week", "day", "category", "merchant"]))
        var by: String
        @Guide(description: "Period", .anyOf(AskData.chartPeriods))
        var period: String
        @Guide(description: "Category id or name; empty for all")
        var category: String
        @Guide(description: "Merchant name; empty for all")
        var merchant: String
        @Guide(description: "Short title, under 6 words")
        var title: String
    }

    func call(arguments a: Arguments) async throws -> String {
        let period = AskData.periodHint(log.question) ?? a.period
        let r = await data.chart(subject: a.subject, by: a.by, period: period, category: a.category, merchant: a.merchant,
                                 title: a.title)
        log.record(r)
        return r.detail
    }
}

// MARK: - View

/// The chart card under an answer. Touch and drag (bars, line) to read a value.
struct AskChartView: View {
    let chart: AskChart
    @State private var selectedLabel: String?
    @State private var selectedDate: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(chart.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ink)
                Text(chart.subtitle).font(Typography.tiny).foregroundStyle(Theme.muted)
            }
            switch chart.style {
            case .bars: bars
            case .line: line
            case .ranked: ranked
            }
            if let note = chart.note {
                Text(note).font(Typography.tiny).foregroundStyle(Theme.muted)
            }
        }
        .padding(12)
        .background(Theme.page, in: .rect(cornerRadius: 12))
    }

    private var bars: some View {
        let selected = selectedLabel.flatMap { l in chart.points.first { $0.label == l } }
        let every = max(1, Int((Double(chart.points.count) / 7).rounded(.up)))
        let shown = Set(chart.points.enumerated().filter { $0.offset % every == 0 }.map(\.element.label))
        return Chart {
            ForEach(chart.points) { p in
                BarMark(x: .value("When", p.label), y: .value("Amount", Fmt.dollars(p.cents)),
                        width: chart.points.count <= 3 ? .fixed(44) : .ratio(0.7))
                    .foregroundStyle(selected == nil || selected?.label == p.label ? Theme.accent : Theme.accent.opacity(0.35))
                    .clipShape(.rect(cornerRadius: 3))
            }
            if let selected {
                RuleMark(x: .value("When", selected.label))
                    .foregroundStyle(.clear)
                    .annotation(position: .top, spacing: 2, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        ChartReadout(title: selected.label, rows: [.init(label: "", value: Fmt.dollars(selected.cents), color: Theme.accent)])
                    }
            }
        }
        .chartXSelection(value: $selectedLabel)
        .chartXAxis {
            AxisMarks { v in
                if let s = v.as(String.self), shown.contains(s) {
                    AxisValueLabel(centered: true) { Text(s) }
                }
            }
        }
        .chartYAxis { AxisMarks(position: .leading) { v in
            AxisGridLine().foregroundStyle(Theme.line)
            AxisValueLabel { if let d = v.as(Double.self) { Text(Fmt.compact(Cents(d * 100))) } }
        } }
        .frame(height: 170)
    }

    private var line: some View {
        // Estimated and real stretches are separate series under one label, so the readout shows one value.
        var series: [TrendChart.Series] = []
        var run: [AskChart.Point] = []
        func flush(_ last: AskChart.Point?) {
            guard let first = run.first else { return }
            var pts = run
            if let last { pts.append(last) }      // join the stretches so the line has no gap
            series.append(.init(id: "s\(series.count)", points: pts.compactMap { p in p.day.map { ChartPoint(date: $0.utcDate, value: Fmt.dollars(p.cents)) } },
                                color: Theme.accent, dashed: first.estimated, label: chart.title))
            run = []
        }
        for p in chart.points {
            if let head = run.first, head.estimated != p.estimated { flush(p) }
            run.append(p)
        }
        flush(nil)
        return TrendChart(series: series, height: 170, fitToData: true, readoutFormat: Self.utcDay)
    }

    private static let utcDay: Date.FormatStyle = {
        var f = Date.FormatStyle.dateTime.month(.abbreviated).day().year()
        f.timeZone = .gmt
        return f
    }()

    /// Name, bar and amount per row. Plain views rather than a chart so long names never collide with bars.
    private var ranked: some View {
        let top = max(chart.points.map(\.cents).max() ?? 1, 1)
        return VStack(alignment: .leading, spacing: 9) {
            ForEach(chart.points) { p in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(p.label).foregroundStyle(Theme.ink).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(Fmt.money(p.cents, cents: false)).foregroundStyle(Theme.muted).monospacedDigit()
                    }
                    .font(.system(size: 12.5))
                    GeometryReader { g in
                        Capsule().fill(Theme.accent)
                            .frame(width: max(4, g.size.width * CGFloat(Double(max(p.cents, 0)) / Double(top))))
                    }
                    .frame(height: 6)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

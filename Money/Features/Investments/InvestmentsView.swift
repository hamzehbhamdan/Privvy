import Charts
import MoneyCore
import SwiftUI

struct InvestmentsView: View {
    @Environment(AppModel.self) private var app

    private var ledger: Ledger { app.ledger }
    /// The accounts listed, the same ones `privvy investments` lists.
    private var accounts: [Account] { InvestmentSummary.shownAccounts(ledger) }
    /// The accounts the headline, the change and the chart count: investment accounts included in net worth.
    private var counted: [Account] { InvestmentSummary.countedAccounts(ledger) }
    private var securities: [String: Security] { Dictionary(ledger.securities.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }

    private func holdings(_ a: Account) -> [Holding] {
        ledger.holdings.filter { $0.accountID == a.id }.sorted { $0.valueCents > $1.valueCents }
    }
    /// Reported balance, falling back to the sum of holdings.
    private func total(_ a: Account) -> Cents {
        InvestmentSummary.total(a, in: ledger)
    }

    var body: some View {
        let shown = accounts
        Page(title: "Investments") {
            if shown.isEmpty {
                emptyState
            } else {
                totalCard.slot(.side)
                InvestmentValueCard().slot(.main)
                allocationCard(shown).slot(.side)
                ForEach(shown) { holdingsCard($0).slot(.main) }
                transactionsCard(shown).slot(.side)
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        if app.isSyncing && ledger.accounts.isEmpty {
            // The demo (or a first sync) is still loading; don't claim there is nothing yet.
            Card("Investments") { LoadingRow(text: "Loading investments") }
        } else {
            noAccountsCard
        }
    }

    private var noAccountsCard: some View {
        Card("Investments") {
            VStack(spacing: 8) {
                Image(systemName: "chart.pie").font(.system(size: 28)).foregroundStyle(Theme.faint)
                Text("No investment accounts yet").font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink)
                Text("Link a brokerage or retirement account from Accounts and your holdings will show up here.")
                    .font(Typography.sub).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 16)
        }
    }

    // MARK: Total

    private var totalCard: some View {
        let counted = counted
        let sum = InvestmentSummary.totalCents(ledger)
        let ids = Set(counted.map(\.id))
        let holdingCount = ledger.holdings.filter { ids.contains($0.accountID) }.count
        let change = changeSince()
        return Card("Total invested",
                    info: "Reported balances across your investment accounts that count toward net worth. The change compares with the earliest reading in the last 30 days and includes any money you added or withdrew, not only market moves.") {
            Text(Fmt.money(sum, cents: false)).font(Typography.big).foregroundStyle(Theme.ink)
            if let asOf = InvestmentSummary.latestValueDay(app.insights.netWorthDays) {
                Text("Latest value on file is from \(Fmt.short(asOf)).")
                    .font(Typography.sub).foregroundStyle(Theme.muted)
            } else if let change {
                let up = change.delta >= 0
                Text("\(Fmt.money(change.delta, cents: false, signed: true)) since \(Fmt.short(change.since))")
                    .font(Typography.sub.monospacedDigit())
                    .foregroundStyle(up ? Theme.accent : Theme.rust)
            } else {
                Text("Change appears after a few days of readings.").font(Typography.sub).foregroundStyle(Theme.muted)
            }
            HStack {
                Text("\(counted.count) account\(counted.count == 1 ? "" : "s")")
                Text("·")
                Text("\(holdingCount) holding\(holdingCount == 1 ? "" : "s")")
            }
            .font(Typography.tiny).foregroundStyle(Theme.muted)
        }
    }

    private func changeSince() -> (delta: Cents, since: DayKey)? {
        let days = app.insights.netWorthDays
        guard let latest = days.last(where: { $0.investmentsCents != nil }), let now = latest.investmentsCents else { return nil }
        let cutoff = latest.day.adding(days: -30)
        guard let base = days.first(where: { $0.day >= cutoff && $0.day < latest.day && $0.investmentsCents != nil }),
              let was = base.investmentsCents else { return nil }
        return (now - was, base.day)
    }

    // MARK: Allocation

    private struct Slice: Identifiable {
        let id: String
        let value: Cents
        let color: Color
    }

    private func slices(_ shown: [Account]) -> [Slice] {
        var byClass: [String: Cents] = [:]
        let ids = Set(shown.map(\.id))
        let securities = securities
        for h in ledger.holdings where ids.contains(h.accountID) {
            byClass[AssetClass.name(securities[h.securityID]?.type), default: 0] += h.valueCents
        }
        return byClass.filter { $0.value > 0 }.sorted { $0.value > $1.value }.enumerated().map {
            Slice(id: $1.key, value: $1.value, color: Theme.palette[$0 % Theme.palette.count])
        }
    }

    @ViewBuilder private func allocationCard(_ shown: [Account]) -> some View {
        let s = slices(shown)
        let sum = max(s.reduce(Cents(0)) { $0 + $1.value }, 1)
        if !s.isEmpty {
            Card("Allocation", info: "Holdings grouped by the security type your broker reports. A holding it gives no value for isn't counted.") {
                HStack(spacing: 18) {
                    Chart(s) { x in
                        SectorMark(angle: .value("Value", Fmt.dollars(x.value)), innerRadius: .ratio(0.62), angularInset: 1.5)
                            .foregroundStyle(x.color)
                            .cornerRadius(3)
                    }
                    .chartLegend(.hidden)
                    .frame(width: 130, height: 130)
                    VStack(spacing: 8) {
                        ForEach(s) { x in
                            HStack(spacing: 8) {
                                Circle().fill(x.color).frame(width: 9, height: 9)
                                Text(x.id).font(Typography.sub).foregroundStyle(Theme.ink)
                                Spacer(minLength: 4)
                                Text(Fmt.percent(Double(x.value) / Double(sum))).font(Typography.sub.monospacedDigit())
                                    .foregroundStyle(Theme.muted)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Holdings

    private func holdingsCard(_ a: Account) -> some View {
        let hs = holdings(a)
        let sum = hs.reduce(Cents(0)) { $0 + $1.valueCents }
        let reported = total(a)
        let differs = !hs.isEmpty && abs(reported - sum) > 100
        return Card(a.name, info: nil, trailing: {
            Text(Fmt.money(reported, cents: false)).font(Typography.amount).foregroundStyle(Theme.ink)
        }) {
            if let mask = a.mask {
                Text("\(a.subtype?.uppercased() ?? "Investment") ····\(mask)").font(Typography.tiny).foregroundStyle(Theme.muted)
            }
            if differs {
                WarningBox(text: "\(a.name) reports \(Fmt.money(reported)), but its holdings add up to \(Fmt.money(sum)). \(hs.contains { $0.reportedValueCents == nil } ? "It doesn't say what some of them are worth." : "The difference is usually cash or a position the broker does not list.")")
            }
            if hs.isEmpty {
                Text("No holdings reported for this account.").font(Typography.sub).foregroundStyle(Theme.muted)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(hs.enumerated()), id: \.element.securityID) { i, h in
                        if i > 0 { Divider().overlay(Theme.line) }
                        holdingRow(h)
                    }
                }
            }
        }
    }

    private func holdingRow(_ h: Holding) -> some View {
        let sec = securities[h.securityID]
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(sec?.ticker ?? sec?.name ?? "Unknown").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
                Text(AssetClass.name(sec?.type)).font(Typography.tiny).foregroundStyle(Theme.muted)
                Spacer()
                Text(Self.reported(h.reportedValueCents)).font(Typography.amount)
                    .foregroundStyle(h.reportedValueCents == nil ? Theme.muted : Theme.ink)
            }
            if let name = sec?.name, sec?.ticker != nil {
                Text(name).font(Typography.tiny).foregroundStyle(Theme.muted).lineLimit(1)
            }
            HStack {
                if let shares = h.reportedQuantity {
                    Text(h.price == 0 ? "\(Self.qty(shares)) held" : "\(Self.qty(shares)) × \(Self.price(h.price))")
                }
                if let d = h.priceAsOf { Text("as of \(Fmt.short(d))") }
                Spacer()
                if let gain = h.gainCents, let basis = h.costBasisCents {
                    Text("\(Fmt.money(gain, cents: false, signed: true)) vs \(Fmt.money(basis, cents: false)) cost")
                        .foregroundStyle(gain >= 0 ? Theme.accent : Theme.rust)
                }
            }
            .font(Typography.tiny.monospacedDigit()).foregroundStyle(Theme.muted)
        }
        .padding(.vertical, 10)
    }

    /// An amount as the bank gave it, or that it didn't.
    private static func reported(_ cents: Cents?) -> String { cents.map { Fmt.money($0) } ?? "Not reported" }

    private static func qty(_ q: Decimal) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 4
        return f.string(from: q as NSDecimalNumber) ?? "\(q)"
    }

    private static func price(_ p: Decimal) -> String {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.currencyCode = "USD"
        return f.string(from: p as NSDecimalNumber) ?? "\(p)"
    }

    // MARK: Transactions

    @ViewBuilder private func transactionsCard(_ shown: [Account]) -> some View {
        let ids = Set(shown.map(\.id))
        let rows = ledger.investmentTxns.filter { ids.contains($0.accountID) }
            .sorted { ($0.day, $1.id) > ($1.day, $0.id) }.prefix(12)
        if !rows.isEmpty {
            Card("Recent activity") {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { i, t in
                        if i > 0 { Divider().overlay(Theme.line) }
                        txnRow(t)
                    }
                }
            }
        }
    }

    private func txnRow(_ t: InvestmentTxn) -> some View {
        let sec = t.securityID.flatMap { securities[$0] }
        let kind = Self.kindLabel(t)
        // Plaid sign: positive amount = money out of the account into a purchase.
        let inflow = t.amountCents < 0
        let account = ledger.accounts.first { $0.id == t.accountID }?.name ?? ""
        return MoneyRow(title: sec?.ticker ?? sec?.name ?? kind,
                        subtitle: "\(kind) · \(Fmt.short(t.day)) · \(account)") {
            Text(Self.reported(t.reportedAmountCents.map { abs($0) }))
                .font(Typography.amount)
                .foregroundStyle(t.reportedAmountCents == nil ? Theme.muted : kind == "Dividend" || (inflow && kind != "Buy") ? Theme.accent : Theme.ink)
        }
    }

    private static func kindLabel(_ t: InvestmentTxn) -> String {
        let sub = (t.subtype ?? "").lowercased()
        if sub.contains("dividend") { return "Dividend" }
        switch t.type.lowercased() {
        case "buy": return "Buy"
        case "sell": return "Sell"
        case "cash": return sub.isEmpty ? "Cash" : sub.capitalized
        case "fee": return "Fee"
        case "transfer": return "Transfer"
        case "": return sub.isEmpty ? "Activity" : sub.capitalized
        default: return t.type.capitalized
        }
    }
}


// MARK: Value over time

/// Investment value over time, with an optional S&P 500 comparison: both as returns from the first day of the range,
/// the portfolio's time-weighted so deposits and withdrawals don't count.
private struct InvestmentValueCard: View {
    @Environment(AppModel.self) private var app
    @AppStorage(SyncedSetting.compareSP500.rawValue) private var compare = false
    @AppStorage(SyncedSetting.backfillPrices.rawValue) private var lookUpPrices = false
    @State private var range: NetWorthRange = .sixMonths
    @State private var closes: [IndexClose]?
    @State private var loading = false
    @State private var failed = false

    private var readings: [(day: DayKey, cents: Cents, estimated: Bool, growth: Double?)] {
        app.insights.netWorthDays.compactMap { d in
            d.investmentsCents.map { (d.day, $0, d.investmentsSource == .estimated, d.investmentsGrowth) }
        }
    }

    /// Whether to offer looking up the funds' prices: the switch is off, and there are tickers held or traded to look up
    /// (not for statement-only accounts, nor in the demo).
    private var offersPrices: Bool {
        !lookUpPrices && !app.isDemo && !InvestmentBackfill.tickersNeedingPrices(app.ledger, today: app.insights.today).isEmpty
    }

    /// Why each account's values are estimates. Missing prices aren't listed while the chart offers to look them up,
    /// nor in the demo, whose funds never are.
    private func gaps(since start: DayKey, offersPrices: Bool) -> [InvestmentHistoryGap] {
        app.insights.investmentGaps.filter {
            $0.estimate.stretch.through >= start && !($0.needsPrices && (offersPrices || app.isDemo))
        }
    }

    private func inRange(_ all: [(day: DayKey, cents: Cents, estimated: Bool, growth: Double?)])
        -> [(day: DayKey, cents: Cents, estimated: Bool, growth: Double?)] {
        guard let start = range.startDay(today: app.insights.today) else { return all }
        return all.filter { $0.day >= start }
    }

    var body: some View {
        let all = readings
        if all.count > 7 {
            Card("Value over time",
                 info: "Your investment accounts' total value by day.\n\nWith the S&P 500 comparison on, both lines show the return since the first day of the range. Yours is time-weighted, like a fund's: each day's change leaves out money you added or withdrew (contributions, deposits, transfers, and the paycheck money behind a workplace plan's buys), so a deposit doesn't read as a gain. For an account that doesn't report its transactions, a one-day jump of more than 15% is taken as money moved.\n\nDays before your first sync are rebuilt from your holdings and trades. Where a fund has no price or may have split, your broker left out some shares, amounts or fund names, or the result doesn't match a balance the account reported, the value is an estimate and drawn dashed.\n\nImported statements set the value on their dates. Between statements it follows the S&P 500; after the latest one it stays at that value until the next.\n\nS&P 500 closes come from Yahoo Finance; the request carries nothing about you. Your funds' own prices are looked up only if you turn that on.",
                 trailing: { toggle }) {
                content(inRange(all))
            }
            .task(id: compare) { await loadIndex() }
        }
    }

    private var toggle: some View {
        Button { compare.toggle() } label: {
            Text("vs S&P 500")
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .foregroundStyle(compare ? Theme.card : Theme.muted)
                .background(compare ? Theme.ink : Theme.line.opacity(0.6), in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(compare ? .isSelected : [])
    }

    @ViewBuilder
    private func content(_ pts: [(day: DayKey, cents: Cents, estimated: Bool, growth: Double?)]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if pts.count > 1 {
                if compare, let closes, !closes.isEmpty {
                    // A value carried forward from an old statement isn't a return: the portfolio line stops there.
                    let asOf = InvestmentSummary.latestValueDay(app.insights.netWorthDays)
                    let sp = IndexSeries.percentChange(IndexSeries.align(closes, to: pts.map(\.day)))
                    // Time-weighted: deposits and withdrawals don't move the line.
                    let mine = InvestmentSummary.returns(days: pts.map(\.day), growth: pts.map(\.growth), asOf: asOf)
                    PercentCompareChart(days: pts.map { $0.day.utcDate }, portfolio: mine, index: sp)
                    HStack(spacing: 14) {
                        legendDot("Portfolio", Theme.accent, mine.last { $0 != nil } ?? nil)
                        legendDot("S&P 500", Theme.amber, sp.last { $0 != nil } ?? nil)
                    }
                    if let asOf, pts.contains(where: { $0.day > asOf }) {
                        Text("Your line stops at \(Fmt.short(asOf)), the latest value on file.")
                            .font(Typography.tiny).foregroundStyle(Theme.muted)
                    }
                } else {
                    TrendChart(series: valueSeries(pts), height: 160, fitToData: true, readoutFormat: .utcDay)
                    if let until = pts.last(where: \.estimated)?.day {
                        Text("Dashed: values through \(Fmt.short(until)) are estimated.")
                            .font(Typography.tiny).foregroundStyle(Theme.muted)
                        let offersPrices = offersPrices
                        ForEach(gaps(since: pts[0].day, offersPrices: offersPrices), id: \.accountID) { gap in
                            Text(Fmt.lessCertain(gap, pricesOn: lookUpPrices, today: app.insights.today))
                                .font(Typography.tiny).foregroundStyle(Theme.muted)
                        }
                        if offersPrices {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text("For closer numbers, look up your funds' daily prices. Only ticker symbols are sent to Yahoo Finance.")
                                    .font(Typography.tiny).foregroundStyle(Theme.muted)
                                Spacer(minLength: 0)
                                Button("Turn on") {
                                    lookUpPrices = true
                                    Task { await app.refreshPrices(recomputeAnyway: true) }
                                }
                                .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accent)
                            }
                        }
                    }
                }
            } else {
                Callout { Text("Not enough readings in this range yet.") }
            }
            if compare, failed {
                Text("S&P 500 data isn't available right now.").font(Typography.sub).foregroundStyle(Theme.muted)
            } else if compare, loading, closes == nil {
                Text("Loading S&P 500…").font(Typography.sub).foregroundStyle(Theme.muted)
            }
            SegmentedTrack(options: [(NetWorthRange.oneWeek, "1W"), (.oneMonth, "1M"), (.threeMonths, "3M"), (.sixMonths, "6M"),
                                     (.oneYear, "1Y"), (.all, "All")], selection: $range)
        }
    }

    /// Estimated and real stretches as separate series; each run starts at the previous run's last point.
    private func valueSeries(_ pts: [(day: DayKey, cents: Cents, estimated: Bool, growth: Double?)]) -> [TrendChart.Series] {
        var runs: [(estimated: Bool, pts: [ChartPoint])] = []
        var prev: ChartPoint?
        for p in pts {
            let cp = ChartPoint(date: p.day.utcDate, value: Fmt.dollars(p.cents))
            if let last = runs.last, last.estimated == p.estimated {
                runs[runs.count - 1].pts.append(cp)
            } else {
                runs.append((p.estimated, prev.map { [$0, cp] } ?? [cp]))
            }
            prev = cp
        }
        return runs.enumerated().map { i, r in
            TrendChart.Series(id: "value\(i)", points: r.pts, color: Theme.accent, dashed: r.estimated, label: "Value")
        }
    }

    private func legendDot(_ label: String, _ color: Color, _ change: Double? = nil) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label).foregroundStyle(Theme.muted)
            if let change {
                Text(String(format: "%+.1f%%", change * 100)).foregroundStyle(Theme.ink).monospacedDigit()
            }
        }
        .font(Typography.sub)
    }

    private func loadIndex() async {
        guard compare else { failed = false; return }
        loading = true
        failed = false
        let result = await MarketIndex.closes()
        closes = result
        failed = result == nil
        loading = false
    }
}

/// Two lines of % change from the first day (portfolio vs S&P 500) with a touch-and-drag readout.
private struct PercentCompareChart: View {
    let days: [Date]
    let portfolio: [Double?]
    let index: [Double?]
    @State private var selected: Date?

    private static let indexColor = Theme.amber

    private func points(_ values: [Double?]) -> [ChartPoint] {
        zip(days, values).compactMap { d, v in v.map { ChartPoint(date: d, value: $0) } }
    }

    private func pct(_ x: Double) -> String { String(format: "%+.1f%%", x * 100) }

    var body: some View {
        let mine = points(portfolio), sp = points(index)
        let snapped = selected.flatMap { nearestDate($0, in: days) }
        Chart {
            ForEach(sp) { p in
                LineMark(x: .value("Day", p.date), y: .value("Change", p.value), series: .value("Series", "sp"))
                    .foregroundStyle(Self.indexColor)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)
            }
            ForEach(mine) { p in
                LineMark(x: .value("Day", p.date), y: .value("Change", p.value), series: .value("Series", "me"))
                    .foregroundStyle(Theme.accent)
                    .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)
            }
            if let snapped {
                RuleMark(x: .value("Selected", snapped))
                    .foregroundStyle(Theme.muted.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(position: .top, spacing: 4,
                                overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        readout(snapped, mine: mine, sp: sp)
                    }
                if let p = mine.first(where: { $0.date == snapped }) {
                    PointMark(x: .value("Day", snapped), y: .value("Change", p.value)).foregroundStyle(Theme.accent).symbolSize(55)
                }
                if let p = sp.first(where: { $0.date == snapped }) {
                    PointMark(x: .value("Day", snapped), y: .value("Change", p.value)).foregroundStyle(Self.indexColor).symbolSize(55)
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                AxisGridLine().foregroundStyle(Theme.line)
                AxisValueLabel {
                    if let d = v.as(Double.self) { Text(String(format: "%.0f%%", d * 100)).font(.system(size: 10.5)).foregroundStyle(Theme.muted) }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisValueLabel(format: .dateTime.month(.abbreviated).day()).font(.system(size: 10.5)).foregroundStyle(Theme.muted)
            }
        }
        .chartYScale(domain: .automatic(includesZero: true))
        .chartXSelection(value: $selected)
        .frame(height: 180)
    }

    private func readout(_ day: Date, mine: [ChartPoint], sp: [ChartPoint]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(day.formatted(Date.FormatStyle.utcDay)).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.muted)
            row("Portfolio", mine.first { $0.date == day }?.value, Theme.accent)
            row("S&P 500", sp.first { $0.date == day }?.value, Self.indexColor)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(Theme.card, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
        .shadow(color: Theme.ink.opacity(0.08), radius: 6, y: 2)
    }

    @ViewBuilder
    private func row(_ label: String, _ value: Double?, _ color: Color) -> some View {
        if let value {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(label).foregroundStyle(Theme.muted)
                Text(pct(value)).foregroundStyle(Theme.ink).monospacedDigit()
            }
            .font(.system(size: 12.5, weight: .medium))
        }
    }
}

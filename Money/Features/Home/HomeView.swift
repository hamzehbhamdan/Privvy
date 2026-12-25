import Charts
import MoneyCore
import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Binding var tab: Tab
    @State private var range: NetWorthRange = .threeMonths
    @State private var selectedDay: HomeDay?

    var body: some View {
        Page(title: "Home") {
            // The Mac sidebar shows when the numbers were updated.
            if !Device.isMac { syncLine }
            HomeNetWorthCard(range: $range).slot(.main)
            HomeWeekCard(selectedDay: $selectedDay).slot(.main)
            HomeBudgetCard { tab = .budget }.slot(.side)
            HomeUpcomingCard().slot(.side)
            HomeLatestCard { tab = .spending }.slot(.side)
        }
        .sheet(item: $selectedDay) { d in
            HomeDaySheet(day: d.day).presentationDetents([.medium, .large]).macSheet(width: 460, height: 560)
        }
        .navigationDestination(for: HomeAccountRoute.self) { AccountDetailView(accountID: $0.id) }
    }

    private var syncLine: some View {
        HStack(spacing: 8) {
            if app.isSyncing {
                ProgressView().controlSize(.small)
                Text("Syncing…")
            } else {
                Text(app.lastSyncAt.map { "Updated \(Fmt.ago($0))" } ?? "Not synced yet")
            }
            Spacer()
        }
        .font(Typography.tiny)
        .foregroundStyle(Theme.muted)
        .padding(.horizontal, 4)
    }
}

/// An account opened from the net worth breakdown.
struct HomeAccountRoute: Hashable {
    let id: String
}

struct HomeDay: Identifiable, Hashable {
    let day: DayKey
    var id: Int { day.raw }
}

// MARK: Net worth

private struct HomeNetWorthCard: View {
    @Environment(AppModel.self) private var app
    @AppStorage(SyncedSetting.backfillPrices.rawValue) private var lookUpPrices = false
    @Binding var range: NetWorthRange

    var body: some View {
        let insights = app.insights
        let points = insights.netWorthPoints(range: range)
        Card("Net worth",
             info: "Net worth is everything you own minus what you owe, across accounts you count.\n\nPast days are rebuilt from today's balances and your transactions, so they are estimates. Dashed stretches are less certain: an account's rebuilt balances don't match one it reported, the day is before an account's history starts, or investment values had to be estimated from the S&P 500. The line under the chart says which.\n\nInvestment values before your first sync are rebuilt from your holdings and trades, priced with each fund's daily close. When a workplace plan like a 401(k) reports its purchases but not the paycheck money behind them, each purchase is treated as paid from that paycheck.\n\nMoney moving between your own accounts, like a card payment or a transfer to savings, counts as your banks report it until the other side shows up. Once both sides have posted, past days are lined up so the move doesn't draw a dip and a jump.\n\nTurn an account off in Accounts to leave it out of every day.") {
            EmptyView()
        } content: {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Fmt.money(insights.netWorthCents, cents: false))
                        .font(Typography.big).foregroundStyle(Theme.ink)
                    changeLabel(points)
                }
                if points.count > 1 {
                    TrendChart(series: series(points), height: 160, fitToData: true, readoutFormat: .utcDay)
                } else {
                    Callout { Text("History appears here once an account has synced.") }
                }
                SegmentedTrack(options: [(NetWorthRange.oneWeek, "1W"), (.oneMonth, "1M"), (.threeMonths, "3M"), (.sixMonths, "6M"),
                                         (.oneYear, "1Y"), (.all, "All")], selection: $range)
                HomeNetWorthParts()
            }
        }
    }

    /// Change over the selected range. When investments were first read partway through the range, it compares
    /// cash and debts only, so a newly linked brokerage doesn't read as growth.
    @ViewBuilder
    private func changeLabel(_ points: [NetWorthDay]) -> some View {
        if points.count > 1, let c = NetWorthSeries.change(app.insights.netWorthDays, over: range, today: app.insights.today) {
            let base = c.cashOnly ? (points.first?.cashCents ?? 0) : c.startCents
            let pct = base != 0 ? Double(c.deltaCents) / Double(abs(base)) : nil
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(Fmt.money(c.deltaCents, cents: false, signed: true)).monospacedDigit()
                    if let pct, abs(pct) < 10 { Text("(\(Fmt.percent(pct)))").monospacedDigit() }
                    Text(c.cashOnly ? "cash and debts since \(dayText(c.startDay))" : "since \(dayText(c.startDay))")
                }
                .foregroundStyle(c.deltaCents >= 0 ? Theme.accent : Theme.rust)
                if c.cashOnly, let since = c.investmentsSince {
                    Text("Investments tracked from \(dayText(since))").foregroundStyle(Theme.muted)
                } else if let until = c.investmentsEstimatedUntil {
                    Text("Investments through \(dayText(until)) are rebuilt estimates").foregroundStyle(Theme.muted)
                }
                ForEach(app.insights.historyGaps.filter { c.startDay < $0.before }, id: \.before) { gap in
                    Text(gapText(gap)).foregroundStyle(Theme.muted)
                }
                if let text = investmentGapText(since: c.startDay) {
                    Text(text).foregroundStyle(Theme.muted)
                }
            }
            .font(Typography.sub)
        }
    }

    /// Why days are dashed: an account's history starts after them, or doesn't match what it reported around them.
    private func gapText(_ gap: NetWorthHistoryGap) -> String {
        switch gap.reason {
        case .historyStarts: "Less certain before \(dayText(gap.before)), when history for \(gap.accountName) starts"
        case .doesNotMatch: "Less certain \(Fmt.span(gap.stretch, andEarlier: gap.andEarlier, today: app.insights.today)): \(gap.accountName) doesn't match a balance it reported"
        }
    }

    /// The investment account whose estimates are the latest, and why, and how many more have some in this range.
    /// Not in the demo, whose funds are never looked up.
    private func investmentGapText(since start: DayKey) -> String? {
        let gaps = app.isDemo ? [] : app.insights.investmentGaps.filter { $0.estimate.stretch.through >= start }
        guard let latest = gaps.first else { return nil }
        let text = Fmt.lessCertain(latest, pricesOn: lookUpPrices, today: app.insights.today)
        return switch gaps.count - 1 {
        case 0: text
        case 1: text + ". 1 more investment account has estimates too."
        case let more: text + ". \(more) more investment accounts have estimates too."
        }
    }

    private func dayText(_ day: DayKey) -> String { Fmt.dated(day, today: app.insights.today) }

    /// Solid and dashed runs as separate series; each run starts at the previous run's last point so the line stays joined.
    private func series(_ points: [NetWorthDay]) -> [TrendChart.Series] {
        var runs: [(approx: Bool, pts: [ChartPoint])] = []
        var prev: ChartPoint?
        for p in points {
            let cp = ChartPoint(date: p.day.utcDate, value: Fmt.dollars(p.totalCents))
            let approx = p.approximate || p.investmentsSource == .estimated
            if let last = runs.last, last.approx == approx {
                runs[runs.count - 1].pts.append(cp)
            } else {
                runs.append((approx, prev.map { [$0, cp] } ?? [cp]))
            }
            prev = cp
        }
        let hasSolid = runs.contains { !$0.approx }
        return runs.enumerated().map { i, r in
            TrendChart.Series(id: "run\(i)", points: r.pts, color: Theme.accent, dashed: r.approx, area: hasSolid && !r.approx,
                              label: "Net worth")
        }
    }
}

// MARK: This week

private struct HomeWeekCard: View {
    @Environment(AppModel.self) private var app
    @Binding var selectedDay: HomeDay?
    @State private var picked: Date?

    var body: some View {
        let today = app.today
        let range = DayRange(today.adding(days: -6), today)
        let daily = app.insights.summary.dailySpending(range: range)
        let total = daily.values.reduce(0, +)
        let sel = pickedDay(range)
        Card("Spend this week", info: "Spending per day for the last seven days, not counting transfers and card payments. Drag across the bars to read each day; \(Device.tap) a bar to see what made it up.") {
            Text(Fmt.money(total, cents: false)).font(Typography.amount).foregroundStyle(Theme.ink)
        } content: {
            Chart(range.days, id: \.self) { d in
                let v = Fmt.dollars(daily[d] ?? 0)
                BarMark(x: .value("Day", spendingDate(d), unit: .day), y: .value("Spent", v), width: .ratio(0.6))
                    .foregroundStyle(d == today ? Theme.accent : Theme.spend)
                    .opacity(sel == nil || sel == d ? 1 : 0.35)
                    .clipShape(.rect(cornerRadius: 5))
                    .accessibilityLabel(Fmt.long(d))
                    .accessibilityValue(Fmt.money(daily[d] ?? 0))
                if sel == d {
                    // An invisible rule carries the readout above the bar.
                    RuleMark(x: .value("Day", spendingDate(d), unit: .day))
                        .foregroundStyle(.clear)
                        .annotation(position: .top, spacing: 4,
                                    overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                            ChartReadout(title: Fmt.long(d), rows: [.init(label: "", value: v, color: d == today ? Theme.accent : Theme.spend)])
                        }
                }
            }
            // Drag to read a day's total; tap a day to see what made it up.
            .chartXSelection(value: $picked)
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onTapGesture { location in
                            guard let frame = proxy.plotFrame,
                                  let date: Date = proxy.value(atX: location.x - geo[frame].origin.x) else { return }
                            if let d = nearestDay(date, range) { selectedDay = HomeDay(day: d) }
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
                AxisMarks(values: .stride(by: .day)) { v in
                    AxisValueLabel(centered: true) {
                        if let date = v.as(Date.self) {
                            Text(date.formatted(.dateTime.weekday(.narrow))).font(.system(size: 11)).foregroundStyle(Theme.muted)
                        }
                    }
                }
            }
            .frame(height: 150)
        }
    }

    private func nearestDay(_ date: Date, _ range: DayRange) -> DayKey? {
        range.days.min { abs(spendingDate($0).timeIntervalSince(date)) < abs(spendingDate($1).timeIntervalSince(date)) }
    }

    private func pickedDay(_ range: DayRange) -> DayKey? { picked.flatMap { nearestDay($0, range) } }
}

private struct HomeDaySheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let day: DayKey

    var body: some View {
        let rows = app.insights.summary.rows
            .filter { $0.txn.day == day && $0.flow == .spending }
            .sorted { $0.txn.amountCents > $1.txn.amountCents }
        let total = rows.reduce(Cents(0)) { $0 + $1.txn.amountCents }
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Spent").foregroundStyle(Theme.muted)
                        Spacer()
                        Text(Fmt.money(total)).font(Typography.mid).foregroundStyle(Theme.ink)
                    }
                    .padding(.bottom, 8)
                    if rows.isEmpty {
                        Callout { Text("No spending on this day.") }
                    }
                    ForEach(rows, id: \.txn.id) { r in
                        HomeTxnRow(txn: r.txn, categoryID: r.categoryID)
                    }
                }
                .padding(16)
            }
            .background(Theme.page)
            .navigationTitle(Fmt.long(day))
            .inlineTitle()
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

// MARK: Budget

private struct HomeBudgetCard: View {
    @Environment(AppModel.self) private var app
    let open: () -> Void

    var body: some View {
        if let s = app.budgetCache[app.insights.currentMonth]?.budget.summary {
            card(s)
        } else {
            Card("Budget") { LoadingRow(text: "Loading budget") }
        }
    }

    /// The "?" sits in the card's header, so the card is not one big button: the figures and the chevron open Budget.
    private func card(_ s: BudgetSummary) -> some View {
        let over = s.freeToSpendCents < 0
        return Card("Budget", info: "Free to spend is this month's plan minus what you have spent and the bills still due. Safe per day spreads that over the days left, today included.") {
            Button(action: open) {
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.faint)
                    .padding(10)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(-10)
            .accessibilityHidden(true)
        } content: {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(over ? "Over by" : "Free to spend").font(Typography.tiny).foregroundStyle(Theme.muted)
                            Text(Fmt.money(abs(s.freeToSpendCents), cents: false))
                                .font(Typography.mid)
                                .foregroundStyle(over ? Theme.rust : Theme.ink)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("Safe per day").font(Typography.tiny).foregroundStyle(Theme.muted)
                            Text(Fmt.money(s.safePerDayCents, cents: false)).font(Typography.mid).foregroundStyle(Theme.ink)
                        }
                    }
                    let plan = max(s.planTotalCents, 1)
                    ProgressBar(fraction: Double(s.spentCents) / Double(plan),
                                committed: Double(max(s.billsDueCents, 0)) / Double(plan),
                                color: s.status == .overPace ? Theme.rust : Theme.accent)
                    Text("\(Fmt.money(s.spentCents, cents: false)) spent of \(Fmt.money(s.planTotalCents, cents: false)), \(budgetDaysLeftText(s))")
                        .font(Typography.tiny).foregroundStyle(Theme.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens Budget")
        }
    }
}

// MARK: Upcoming

private struct HomeUpcomingCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let items = app.insights.upcoming(days: 7)
        Card("Next 7 days", info: "Recurring bills not yet paid this month, card payments that are due, and paychecks expected from your usual schedule.") {
            EmptyView()
        } content: {
            if items.isEmpty {
                Callout { Text("Nothing due in the next week.") }
            } else {
                VStack(spacing: 0) {
                    ForEach(items) { item in
                        MoneyRow(title: item.title,
                                 subtitle: "\(Fmt.relative(item.day, today: app.today)) · \(item.kind.label)",
                                 dotColor: item.kind == .income ? Theme.accent : Theme.muted) {
                            Text(item.kind == .income ? "+" + Fmt.money(item.cents) : Fmt.money(item.cents))
                                .font(Typography.amount)
                                .foregroundStyle(item.kind == .income ? Theme.accent : Theme.ink)
                        }
                    }
                }
            }
        }
    }
}

// MARK: Latest

private struct HomeLatestCard: View {
    @Environment(AppModel.self) private var app
    let seeAll: () -> Void

    var body: some View {
        let rows = app.insights.latestCounted(8)
        Card("Latest transactions") {
            Button("See all", action: seeAll).font(Typography.sub).foregroundStyle(Theme.accent)
        } content: {
            if rows.isEmpty {
                Callout { Text("No transactions yet.") }
            } else {
                VStack(spacing: 0) {
                    ForEach(rows, id: \.txn.id) { r in
                        HomeTxnRow(txn: r.txn, categoryID: r.categoryID, showDate: true)
                    }
                }
            }
        }
    }
}

private struct HomeTxnRow: View {
    @Environment(AppModel.self) private var app
    let txn: Transaction
    let categoryID: CategoryID
    var showDate = false

    /// "Today · Harbor Rewards ••6604 · Pending", then without the digits, then without the account.
    private var subtitleVariants: [String] {
        func line(_ account: String?) -> String {
            [showDate ? Fmt.relative(txn.day, today: app.today) : nil, account, txn.pending ? "Pending" : nil]
                .compactMap { $0 }.joined(separator: " · ")
        }
        return (spendingAccountWordings(app.insights, txn.accountID).map { line($0) } + [line(nil)]).filter { !$0.isEmpty }
    }

    var body: some View {
        let cat = app.insights.category(categoryID)
        let income = txn.amountCents < 0
        HStack(spacing: 12) {
            Circle().fill(cat.color).frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(txn.displayMerchant).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                FittingText(subtitleVariants)
            }
            Spacer(minLength: 8)
            Text(Fmt.money(-txn.amountCents, signed: income))
                .font(Typography.amount)
                .foregroundStyle(income ? Theme.accent : Theme.ink)
        }
        .padding(.vertical, 9)
    }
}

// MARK: Assets and debts

/// A row under the net worth chart that opens to the assets and debts bar and every account and manual asset behind
/// the total. The lines add up to the headline. Stays open or closed between launches.
private struct HomeNetWorthParts: View {
    @Environment(AppModel.self) private var app
    @AppStorage("home.netWorthPartsOpen") private var open = false

    var body: some View {
        let parts = NetWorthParts.build(app.insights)
        VStack(alignment: .leading, spacing: 14) {
            Rectangle().fill(Theme.line).frame(height: 1)
            Button {
                withAnimation(.snappy) { open.toggle() }
            } label: {
                HStack(spacing: 10) {
                    Text("Assets and debts").font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink)
                    Spacer(minLength: 8)
                    if !open {
                        dot(Theme.accent)
                        Text(Fmt.compact(parts.assetsCents)).monospacedDigit().foregroundStyle(Theme.ink)
                        dot(Theme.rust).padding(.leading, 4)
                        Text(Fmt.compact(parts.debtsCents)).monospacedDigit().foregroundStyle(Theme.ink)
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .font(Typography.sub)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Assets \(Fmt.money(parts.assetsCents, cents: false)), debts \(Fmt.money(parts.debtsCents, cents: false))")
            .accessibilityHint(open ? "Hides the accounts" : "Shows every account behind your net worth")

            if open {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(spacing: 8) {
                        StackBar(segments: [.init(id: "assets", value: Double(max(parts.assetsCents, 0)), color: Theme.accent),
                                            .init(id: "debts", value: Double(max(parts.debtsCents, 0)), color: Theme.rust)])
                        HStack {
                            legend("Assets", Fmt.compact(parts.assetsCents), Theme.accent)
                            Spacer()
                            legend("Debts", Fmt.compact(parts.debtsCents), Theme.rust)
                        }
                    }
                    if parts.assets.isEmpty && parts.debts.isEmpty {
                        Text("Link a bank or add a manual asset in Accounts to see what makes up your net worth.")
                            .font(Typography.sub).foregroundStyle(Theme.muted)
                    }
                    if !parts.assets.isEmpty {
                        side("Assets", total: parts.assetsCents, groups: parts.assets, color: Theme.accent)
                    }
                    if !parts.debts.isEmpty {
                        side("Debts", total: parts.debtsCents, groups: parts.debts, color: Theme.rust)
                    }
                    footer(parts)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    /// Assets or debts: a header with the total, then each group and its accounts.
    private func side(_ title: String, total: Cents, groups: [NetWorthParts.Group], color: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                dot(color)
                Text(title).font(Typography.cardTitle).foregroundStyle(Theme.ink)
                Spacer()
                Text(Fmt.money(total, cents: false)).font(Typography.amount).foregroundStyle(Theme.ink)
            }
            ForEach(groups) { g in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(g.title.uppercased()).font(.system(size: 11, weight: .semibold)).tracking(0.4)
                        Spacer()
                        if g.lines.count > 1 { Text(Fmt.money(g.cents, cents: false)).monospacedDigit() }
                    }
                    .font(Typography.tiny).foregroundStyle(Theme.muted)
                    .padding(.top, 4)
                    ForEach(g.lines) { line in row(line) }
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ line: NetWorthParts.Line) -> some View {
        let content = HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(line.name).font(Typography.body).foregroundStyle(Theme.ink).lineLimit(1)
                if !line.detail.isEmpty {
                    Text(line.detail).font(Typography.tiny).foregroundStyle(Theme.muted).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text(Fmt.money(line.cents)).font(Typography.body).monospacedDigit().foregroundStyle(Theme.ink)
            if line.accountID != nil {
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.faint)
            }
        }
        .padding(.vertical, 6)
        .contentShape(.rect)
        if let id = line.accountID {
            NavigationLink(value: HomeAccountRoute(id: id)) { content }.buttonStyle(.plain)
        } else {
            content
        }
    }

    /// Assets minus debts, the headline figure.
    private func footer(_ parts: NetWorthParts) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack {
                Text("Net worth").font(Typography.cardTitle).foregroundStyle(Theme.ink)
                Spacer()
                Text(Fmt.money(parts.totalCents, cents: false)).font(Typography.amount).foregroundStyle(Theme.ink)
            }
        }
    }

    private func legend(_ label: String, _ value: String, _ color: Color) -> some View {
        HStack(spacing: 6) {
            dot(color)
            Text(label).foregroundStyle(Theme.muted)
            Text(value).foregroundStyle(Theme.ink).monospacedDigit()
        }
        .font(Typography.sub)
    }

    private func dot(_ color: Color) -> some View {
        Circle().fill(color).frame(width: 8, height: 8)
    }
}

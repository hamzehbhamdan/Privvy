import MoneyCore
import SwiftUI

enum SpendingCategoryMode: String, Hashable {
    case thisMonth, lastMonth, average
}

struct SpendingOverviewSection: View {
    @Environment(AppModel.self) private var app
    @State private var mode: SpendingCategoryMode = .thisMonth
    @AppStorage(SyncedSetting.monthsBack.rawValue) private var compareBack = 1

    var body: some View {
        let ins = app.insights
        trendCard(ins).slot(.main)
        categoriesCard(ins).slot(.side)
        aiCard(ins).slot(.side)
        cashFlowCard(ins).slot(.main)
        incomeCard(ins).slot(.main)
        cardBillsCard(ins).slot(.main)
        merchantsCard(ins).slot(.side)
    }

    // MARK: Apple Intelligence

    /// Shown once Apple Intelligence has sorted something, or has guesses waiting.
    @ViewBuilder
    private func aiCard(_ ins: Insights) -> some View {
        let sorted = ins.ledger.merchantMap.filter { $0.source == .model }.count
        let waiting = app.aiReview.count
        if sorted > 0 || waiting > 0 {
            NavigationLink(value: SpendingRoute.review) {
                HStack(spacing: 12) {
                    Image(systemName: "sparkles").font(.system(size: 18)).foregroundStyle(Theme.accent)
                        .frame(width: 36, height: 36).background(Theme.accentSoft, in: .circle)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Apple Intelligence sorted \(sorted) merchant\(sorted == 1 ? "" : "s")")
                            .font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink)
                        Text(waiting > 0 ? "\(waiting) need\(waiting == 1 ? "s" : "") a look" : "\(Device.Tap) to review or change them")
                            .font(Typography.sub).foregroundStyle(waiting > 0 ? Theme.amber : Theme.muted)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.faint)
                }
                .padding(16)
                .background(Theme.card, in: .rect(cornerRadius: Theme.cardRadius))
                .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).stroke(Theme.ink.opacity(0.05)))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: Trend

    private func trendCard(_ ins: Insights) -> some View {
        let cur = ins.currentMonth
        let thisCum = ins.summary.cumulativeSpending(month: cur, throughDay: ins.today.day)
        let otherCum = Compare.cumulative(ins.summary, back: compareBack, from: cur, days: cur.daysInMonth)
        let plan = app.budgetCache[cur]?.budget.summary.planTotalCents ?? 0
        let thisPoints = thisCum.enumerated().map {
            ChartPoint(date: spendingDate(DayKey(cur.year, cur.month, $0.offset + 1)), value: Fmt.dollars($0.element))
        }
        let otherPoints = otherCum.enumerated().map {
            ChartPoint(date: spendingDate(DayKey(cur.year, cur.month, $0.offset + 1)), value: Fmt.dollars($0.element))
        }
        let spent = thisCum.last ?? 0
        let otherSoFar = otherCum.isEmpty ? 0 : otherCum[min(ins.today.day, otherCum.count) - 1]
        let otherName = Compare.label(compareBack, from: cur)
        let thisName = Compare.monthName(cur)
        return Card("Spending this month",
                    info: "Running total of spending from day 1, compared with the same days of the period you pick. The 12-month average averages the running totals of the last 12 months.\n\nThe dashed amber line is your plan for the month.",
                    trailing: { CompareMenu(back: $compareBack, month: cur) }) {
            VStack(alignment: .leading, spacing: 4) {
                Text(Fmt.money(spent, cents: false)).font(Typography.big).foregroundStyle(Theme.ink)
                Text(compareText(spent: spent, otherSoFar: otherSoFar, cur: cur))
                    .font(Typography.sub).foregroundStyle(Theme.muted)
            }
            TrendChart(series: [
                .init(id: "other", points: otherPoints, color: Theme.faint, dashed: true, label: otherName),
                .init(id: "this", points: thisPoints, color: Theme.accent, area: true, label: thisName),
            ], reference: plan > 0 ? (Fmt.dollars(plan), "Plan \(Fmt.compact(plan))") : nil, height: 190)
            HStack(spacing: 16) {
                legend(Theme.accent, thisName)
                legend(Theme.faint, otherName)
            }
        }
    }

    private func compareText(spent: Cents, otherSoFar: Cents, cur: MonthKey) -> String {
        guard otherSoFar > 0 else { return "so far this month" }
        let diff = spent - otherSoFar
        let phrase = Compare.phrase(compareBack, from: cur)
        if diff == 0 { return "so far, the same as \(phrase)" }
        return "so far, \(Fmt.money(abs(diff), cents: false)) \(diff > 0 ? "more" : "less") than \(phrase)"
    }

    private func legend(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text).font(Typography.tiny).foregroundStyle(Theme.muted)
        }
    }

    // MARK: Categories

    private func categoryData(_ ins: Insights) -> (values: [CategoryID: Cents], range: DayRange) {
        let cur = ins.currentMonth
        switch mode {
        case .thisMonth:
            let r = ins.monthToDate
            return (ins.summary.spendingByCategory(range: r), r)
        case .lastMonth:
            let r = DayRange(cur.previous.firstDay, cur.previous.lastDay)
            return (ins.summary.spendingByCategory(range: r), r)
        case .average:
            let r = DayRange(cur.adding(months: -12).firstDay, cur.previous.lastDay)
            return (ins.summary.baselineAverage(before: cur, months: 12), r)
        }
    }

    private func categoriesCard(_ ins: Insights) -> some View {
        let data = categoryData(ins)
        let rows = data.values.filter { $0.value != 0 }.sorted { ($1.value, $0.key) < ($0.value, $1.key) }
        let total = rows.reduce(Cents(0)) { $0 + $1.value }
        let positive = rows.filter { $0.value > 0 }.reduce(Cents(0)) { $0 + $1.value }
        return Card("Categories", info: "Spending by category with refunds netted out. \(Device.Tap) a category to see exactly the transactions that make up its total.") {
            SegmentedTrack(options: [(SpendingCategoryMode.thisMonth, "This month"), (.lastMonth, "Last month"), (.average, "12-mo avg")],
                           selection: $mode)
            HStack(alignment: .firstTextBaseline) {
                Text(mode == .average ? "Average per month" : "Total").font(Typography.sub).foregroundStyle(Theme.muted)
                Spacer()
                Text(Fmt.money(total)).font(Typography.mid).foregroundStyle(Theme.ink)
            }
            if rows.isEmpty {
                Text("No spending in this period.").font(Typography.sub).foregroundStyle(Theme.muted)
            }
            VStack(spacing: 0) {
                ForEach(rows, id: \.key) { row in
                    let cat = ins.category(row.key)
                    NavigationLink {
                        SpendingCategoryDetail(categoryID: row.key, range: data.range, mode: mode, averageCents: mode == .average ? row.value : nil)
                    } label: {
                        VStack(spacing: 7) {
                            HStack(spacing: 10) {
                                Circle().fill(cat.color).frame(width: 10, height: 10)
                                Text(cat.name).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink)
                                Spacer(minLength: 8)
                                Text(Fmt.money(row.value)).font(Typography.amount).foregroundStyle(Theme.ink)
                                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.faint)
                            }
                            ProgressBar(fraction: positive > 0 ? Double(max(row.value, 0)) / Double(positive) : 0, color: cat.color, height: 6)
                        }
                        .padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: Cash flow

    private func cashFlowCard(_ ins: Insights) -> some View {
        let f = ins.summary.cashFlow(range: ins.monthToDate)
        return Card("Cash flow", info: "Income and spending this month so far. Transfers between your own accounts and card payments are left out. Money moved to or from accounts you have not linked is shown separately.") {
            HStack(alignment: .top) {
                flowCell("In", Fmt.money(f.income, cents: false), Theme.accent)
                flowCell("Out", Fmt.money(f.spending, cents: false), Theme.ink)
                flowCell("Net", Fmt.money(f.net, cents: false, signed: true), f.net >= 0 ? Theme.accent : Theme.rust)
            }
            if f.movedOut != 0 || f.movedIn != 0 {
                Callout {
                    Text("Moved out \(Fmt.money(f.movedOut, cents: false)) · Moved in \(Fmt.money(f.movedIn, cents: false)), not counted above.")
                }
            }
            if f.pendingSpending > 0 {
                Text("\(Fmt.money(f.pendingSpending)) of spending is still pending.").font(Typography.tiny).foregroundStyle(Theme.muted)
            }
        }
    }

    private func flowCell(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(Typography.tiny).foregroundStyle(Theme.muted)
            Text(value).font(Typography.mid).foregroundStyle(color).minimumScaleFactor(0.7).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Income

    private func incomeCard(_ ins: Insights) -> some View {
        let lines = ins.summary.income(range: ins.monthToDate)
        let received = lines.reduce(Cents(0)) { $0 + $1.cents }
        let expected = ins.payroll.expected(month: ins.currentMonth, today: ins.today)
        let expectedTotal = expected.reduce(Cents(0)) { $0 + $1.cents }
        let all = received + expectedTotal
        return Card("Income", info: "Received is income that has landed this month. Expected comes from your detected paycheck schedule.") {
            HStack(alignment: .firstTextBaseline) {
                Text(Fmt.money(received, cents: false)).font(Typography.mid).foregroundStyle(Theme.accent)
                Text("received").font(Typography.sub).foregroundStyle(Theme.muted)
                Spacer()
                if expectedTotal > 0 {
                    Text("\(Fmt.money(expectedTotal, cents: false)) still expected").font(Typography.sub).foregroundStyle(Theme.muted)
                }
            }
            if all > 0 { ProgressBar(fraction: Double(received) / Double(all), color: Theme.accent, height: 8) }
            ForEach(lines, id: \.categoryID) { l in
                HStack {
                    Circle().fill(ins.category(l.categoryID).color).frame(width: 8, height: 8)
                    Text(ins.category(l.categoryID).name).font(Typography.body).foregroundStyle(Theme.ink)
                    Text("\(l.count)×").font(Typography.tiny).foregroundStyle(Theme.muted)
                    Spacer()
                    Text(Fmt.money(l.cents)).font(Typography.amount).foregroundStyle(Theme.ink)
                }
            }
            ForEach(expected, id: \.day) { d in
                HStack {
                    Text("Paycheck").font(Typography.body).foregroundStyle(Theme.ink)
                    Text(Fmt.short(d.day)).font(Typography.tiny).foregroundStyle(Theme.muted)
                    if d.isOverdue { StatusTag(text: "Late", tone: .warn) }
                    Spacer()
                    Text(Fmt.money(d.cents)).font(Typography.amount).foregroundStyle(Theme.muted)
                }
            }
            if lines.isEmpty && expected.isEmpty {
                Text("No income yet this month.").font(Typography.sub).foregroundStyle(Theme.muted)
            }
        }
    }

    // MARK: Card bills

    private func cardBillsCard(_ ins: Insights) -> some View {
        let bills = ins.ledger.liabilities.compactMap { l -> (Account, Liability)? in
            guard let a = ins.ledger.account(l.accountID), a.kind == .credit else { return nil }
            return (a, l)
        }.sorted { ($0.1.dueDay ?? DayKey(raw: 99_991_231)) < ($1.1.dueDay ?? DayKey(raw: 99_991_231)) }
        return Card("Card bills", info: "Statement balance, minimum payment and due date as reported by your card issuers.") {
            if bills.isEmpty {
                Text("No card statements yet.").font(Typography.sub).foregroundStyle(Theme.muted)
            }
            ForEach(Array(bills.enumerated()), id: \.offset) { _, b in
                let (acct, l) = b
                HStack(spacing: 12) {
                    InitialDot(name: acct.name, color: Theme.rust)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(acct.displayName).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                        Text(billSubtitle(l)).font(Typography.tiny).foregroundStyle(Theme.muted).lineLimit(1)
                        if l.statementPaid {
                            StatusTag(text: "Paid", tone: .neutral)
                        } else if let due = l.dueDay {
                            let days = due.days(since: ins.today)
                            if days < 0 { StatusTag(text: "Past due date", tone: .bad) }
                            else if days <= 7 { StatusTag(text: days == 0 ? "Due today" : "Due in \(days) days", tone: .warn) }
                        }
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(Fmt.money(l.statementCents ?? 0)).font(Typography.amount).foregroundStyle(Theme.ink)
                        Text("statement").font(Typography.tiny).foregroundStyle(Theme.muted)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func billSubtitle(_ l: Liability) -> String {
        var parts: [String] = []
        if let due = l.dueDay { parts.append("Due \(Fmt.short(due))") }
        if let m = l.minPaymentCents { parts.append("minimum \(Fmt.money(m))") }
        return parts.isEmpty ? "No due date reported" : parts.joined(separator: " · ")
    }

    // MARK: Merchants

    private func merchantsCard(_ ins: Insights) -> some View {
        let top = ins.summary.topMerchants(range: ins.monthToDate, limit: 5)
        return Card("Top merchants", info: "Where the most money went this month, with refunds netted out.") {
            if top.isEmpty { Text("No spending yet this month.").font(Typography.sub).foregroundStyle(Theme.muted) }
            ForEach(top, id: \.normalized) { m in
                MoneyRow(title: m.merchant, subtitle: "\(m.count) \(m.count == 1 ? "payment" : "payments")") {
                    Text(Fmt.money(m.cents)).font(Typography.amount).foregroundStyle(Theme.ink)
                }
            }
        }
    }
}

/// A category's rows for a period. The total shown is the sum of the rows listed.
struct SpendingCategoryDetail: View {
    @Environment(AppModel.self) private var app
    let categoryID: CategoryID
    let range: DayRange
    let mode: SpendingCategoryMode
    var averageCents: Cents?
    @State private var editing: Transaction?

    var body: some View {
        let ins = app.insights
        let cat = ins.category(categoryID)
        let rows = ins.summary.spendingRows(category: categoryID, range: range)
        let total = rows.reduce(Cents(0)) { $0 + $1.amountCents }
        Page(title: cat.name) {
            Card(periodTitle(ins)) {
                HStack(alignment: .firstTextBaseline) {
                    Circle().fill(cat.color).frame(width: 12, height: 12)
                    Text(Fmt.money(total)).font(Typography.big).foregroundStyle(Theme.ink)
                    Spacer()
                    Text("\(rows.count) \(rows.count == 1 ? "transaction" : "transactions")").font(Typography.sub).foregroundStyle(Theme.muted)
                }
                if let averageCents {
                    Text("About \(Fmt.money(averageCents)) a month").font(Typography.sub).foregroundStyle(Theme.muted)
                }
            }
            Card("Transactions") {
                if rows.isEmpty {
                    Text("Nothing in this period.").font(Typography.sub).foregroundStyle(Theme.muted)
                } else {
                    SpendingGroupedRows(rows: rows.map { ($0, nil) }, today: ins.today, showCategory: false) { editing = $0 }
                }
            }
        }
        .inlineTitle()
        .sheet(item: $editing) { SpendingEditSheet(txn: $0).macSheet(width: 460, height: 620) }
    }

    private func periodTitle(_ ins: Insights) -> String {
        switch mode {
        case .thisMonth: "\(Fmt.month(ins.currentMonth))"
        case .lastMonth: "\(Fmt.month(ins.currentMonth.previous))"
        case .average: "\(Fmt.month(range.start.monthKey)) to \(Fmt.month(range.end.monthKey))"
        }
    }
}

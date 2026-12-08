import MoneyCore
import SwiftUI

struct SpendingReportsSection: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let ins = app.insights
        // Every card here uses the same last 12 complete months as the chart. A month still in progress would
        // read as a sudden drop on a line, and a half month would skew the averages.
        let months = (1...12).map { ins.currentMonth.adding(months: -(13 - $0)) }
        let range = DayRange(months[0].firstDay, months[11].lastDay)
        let totals = ins.summary.monthlyTotals(months: months)
        trendCard(months: months, totals: totals).slot(.main)
        totalsCard(months: months, totals: totals).slot(.side)
        merchantsCard(ins, range: range).slot(.side)
        incomeSourcesCard(ins, range: range, months: months, totals: totals).slot(.main)
    }

    private func trendCard(months: [MonthKey], totals: [MonthKey: MonthTotals]) -> some View {
        let points = months.flatMap { m -> [MonthlyLineChart.Point] in
            let income = totals[m]?.income ?? 0, spending = totals[m]?.spending ?? 0
            return [.init(month: spendingDate(m.firstDay), kind: "Income", value: Fmt.dollars(income)),
                    .init(month: spendingDate(m.firstDay), kind: "Spending", value: Fmt.dollars(spending))]
        }
        return Card("Income and spending", info: "The last 12 full months. This month isn't included until it ends, here or in the cards below.") {
            MonthlyLineChart(points: points, title: "Income and spending")
            HStack(spacing: 16) {
                dot(Theme.accent, "Income")
                dot(Theme.spend, "Spending")
            }
        }
    }

    private func dot(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text).font(Typography.tiny).foregroundStyle(Theme.muted)
        }
    }

    private func totalsCard(months: [MonthKey], totals: [MonthKey: MonthTotals]) -> some View {
        let income = months.reduce(Cents(0)) { $0 + (totals[$1]?.income ?? 0) }
        let spending = months.reduce(Cents(0)) { $0 + (totals[$1]?.spending ?? 0) }
        let net = income - spending
        return Card("12-month totals", info: "Adds up the twelve full months in the chart above, not this month. Transfers and card payments are not counted.") {
            totalRow("Income", Fmt.money(income, cents: false), Theme.accent)
            Divider().overlay(Theme.line)
            totalRow("Spending", Fmt.money(spending, cents: false), Theme.ink)
            Divider().overlay(Theme.line)
            totalRow("Net", Fmt.money(net, cents: false, signed: true), net >= 0 ? Theme.accent : Theme.rust)
        }
    }

    private func totalRow(_ label: String, _ value: String, _ color: Color) -> some View {
        HStack {
            Text(label).font(Typography.body).foregroundStyle(Theme.ink)
            Spacer()
            Text(value).font(Typography.mid).foregroundStyle(color)
        }
    }

    private func merchantsCard(_ ins: Insights, range: DayRange) -> some View {
        let top = ins.summary.topMerchants(range: range, limit: 10)
        return Card("Top merchants, 12 months", info: "Where you spent the most over the twelve full months in the chart above, not this month.") {
            if top.isEmpty { Text("No spending yet.").font(Typography.sub).foregroundStyle(Theme.muted) }
            ForEach(top, id: \.normalized) { m in
                MoneyRow(title: m.merchant, subtitle: "\(m.count) \(m.count == 1 ? "payment" : "payments")") {
                    Text(Fmt.money(m.cents, cents: false)).font(Typography.amount).foregroundStyle(Theme.ink)
                }
            }
        }
    }

    private func incomeSourcesCard(_ ins: Insights, range: DayRange, months: [MonthKey], totals: [MonthKey: MonthTotals]) -> some View {
        let lines = ins.summary.income(range: range)
        // Average over months that have any activity, so a short history is not diluted.
        let active = Int64(max(1, months.filter { (totals[$0]?.income ?? 0) > 0 || (totals[$0]?.spending ?? 0) > 0 }.count))
        let hasPlan = ins.ledger.budgets.contains { $0.month == ins.currentMonth }
        let inputs = app.budgetCache[ins.currentMonth]?.inputs
        func plan(_ id: CategoryID) -> Cents? {
            guard hasPlan, let inputs else { return nil }
            switch id {
            case .salary: return inputs.takeHomeCents
            case .contractor: return inputs.sideIncomeCents
            default: return nil
            }
        }
        return Card("Income sources", info: "Average month is the total for the twelve full months in the chart above, divided by the months with data. The plan column appears once you have saved a budget for this month.") {
            HStack {
                Text("Source").frame(maxWidth: .infinity, alignment: .leading)
                Text("Avg month").frame(width: 82, alignment: .trailing)
                if hasPlan { Text("Plan").frame(width: 72, alignment: .trailing) }
            }
            .font(Typography.tiny).foregroundStyle(Theme.muted)
            if lines.isEmpty { Text("No income in the last 12 months.").font(Typography.sub).foregroundStyle(Theme.muted) }
            ForEach(lines, id: \.categoryID) { l in
                HStack {
                    HStack(spacing: 8) {
                        Circle().fill(ins.category(l.categoryID).color).frame(width: 8, height: 8)
                        Text(ins.category(l.categoryID).name).font(Typography.body).foregroundStyle(Theme.ink).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(Fmt.money(l.cents / active, cents: false)).font(Typography.amount).foregroundStyle(Theme.ink)
                        .frame(width: 82, alignment: .trailing)
                    if hasPlan {
                        Text(plan(l.categoryID).map { Fmt.money($0, cents: false) } ?? "–").font(Typography.amount).foregroundStyle(Theme.muted)
                            .frame(width: 72, alignment: .trailing)
                    }
                }
                .padding(.vertical, 4)
                Divider().overlay(Theme.line)
            }
        }
    }
}

import MoneyCore
import SwiftUI

/// Where a category came from, in words.
func categorySourceLabel(_ source: CategorySource) -> String {
    switch source {
    case .rule: "Set by a rule"
    case .user: "Set by you"
    case .merchantMap: "Learned for this merchant"
    case .plaid: "From your bank"
    case .model: "Set by Apple Intelligence"
    case .none: "Not categorized yet"
    }
}

/// One merchant: totals, a year of monthly spending, its rule, and every transaction.
struct MerchantDetailView: View {
    @Environment(AppModel.self) private var app
    let merchant: String
    @State private var editing: Transaction?
    @State private var limit = 40
    @State private var memo = Memo<InsightsStamp, History>()

    /// This merchant's rows (from visible, counted accounts) and its last 12 full months, found once per change in the
    /// data instead of scanning every transaction on each redraw.
    private struct History {
        var rows: [ClassifiedTransaction]
        var months: [MerchantMonth]
    }

    var body: some View {
        let ins = app.insights
        let summary = app.merchants.first { $0.id == merchant }
        let history = memo.get(app.stamp) {
            let rows = ins.counted(MerchantDirectory.rows(for: merchant, in: ins.summary.rows))
            // Full months only: a month in progress would read as a drop on the line.
            return History(rows: rows, months: MerchantDirectory.monthly(for: merchant, in: rows,
                                                                         today: ins.currentMonth.adding(months: -1).lastDay))
        }
        let rows = history.rows
        Page(title: summary?.name ?? merchant) {
            if let summary {
                header(summary, ins)
                categoryCard(summary, ins)
                if summary.spendingCents != 0 { chartCard(history.months) }
            }
            Card("Transactions", warning: rows.isEmpty ? nil : "\(rows.count)") {
                if rows.isEmpty {
                    Text("No transactions.").font(Typography.sub).foregroundStyle(Theme.muted)
                } else {
                    SpendingGroupedRows(rows: rows.prefix(limit).map { ($0.txn, $0.flow) }, today: ins.today, showCategory: false) {
                        editing = $0
                    }
                    if rows.count > limit {
                        Button("Show more") { limit += 40 }.buttonStyle(.pillGhost).frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .sheet(item: $editing) { SpendingEditSheet(txn: $0).macSheet(width: 460, height: 620) }
    }

    private func header(_ m: MerchantSummary, _ ins: Insights) -> some View {
        let isIncome = m.incomeCents > m.spendingCents
        return Card(isIncome ? "Received" : "Spent", warning: "since \(Fmt.dated(m.firstDay, today: ins.today))") {
            Text(Fmt.money(isIncome ? m.incomeCents : m.spendingCents, cents: false))
                .font(Typography.big).foregroundStyle(Theme.ink)
            HStack(spacing: 18) {
                stat("Transactions", "\(m.count)")
                stat("Usually", Fmt.money(m.typicalCents))
                stat("Last", Fmt.relative(m.lastDay, today: ins.today))
            }
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(Typography.tiny).foregroundStyle(Theme.muted)
            Text(value).font(.system(size: 15, weight: .medium)).monospacedDigit().foregroundStyle(Theme.ink)
        }
    }

    private func categoryCard(_ m: MerchantSummary, _ ins: Insights) -> some View {
        let cat = ins.category(m.categoryID)
        let rule = ins.ledger.rules
            .filter { r in Categorizer.matches(r, Transaction(id: "", accountID: "", day: ins.today, amountCents: m.typicalCents, name: m.id), merchant: m.id) }
            .filter { $0.matchKind == .merchantEquals || $0.matchKind == .merchantContains }
            .min { $0.priority < $1.priority }
        let cats = ins.ledger.categories.filter { $0.kind != .transfer || $0.id == .transfer }.sorted { $0.sortOrder < $1.sortOrder }
        return Card("Category", info: "Changing it here adds a rule, so every past and future transaction from this merchant goes to the category you pick. Rules come before your bank's categories and Apple Intelligence.") {
            HStack(spacing: 10) {
                Circle().fill(cat.color).frame(width: 12, height: 12)
                VStack(alignment: .leading, spacing: 2) {
                    Text(cat.name).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink)
                    Text(rule != nil ? "Set by a rule" : categorySourceLabel(m.categorySource))
                        .font(Typography.tiny).foregroundStyle(Theme.muted)
                }
                Spacer()
                Menu {
                    ForEach(cats) { c in
                        Button(c.name) { Task { await app.setMerchantCategory(m.id, to: c.id) } }
                    }
                } label: {
                    Text("Always use…").font(.system(size: 14, weight: .medium))
                }
                .tint(Theme.accent)
                .inlineMenu()
            }
            if let rule {
                HStack {
                    Text(RuleDescriber.condition(rule) { ins.accountName($0) })
                        .font(Typography.sub).foregroundStyle(Theme.muted)
                    Spacer()
                    Button("Remove rule", role: .destructive) { Task { await app.deleteRule(rule.id) } }
                        .font(.system(size: 13, weight: .medium))
                }
            }
        }
    }

    private func chartCard(_ months: [MerchantMonth]) -> some View {
        let points = months.map {
            MonthlyLineChart.Point(month: spendingDate($0.month.firstDay), kind: "Spending", value: Fmt.dollars(max($0.spendingCents, 0)))
        }
        let active = months.filter { $0.count > 0 }
        let avg = active.isEmpty ? 0 : active.reduce(Cents(0)) { $0 + $1.spendingCents } / Cents(active.count)
        return Card("Last 12 full months", warning: active.isEmpty ? nil : "\(Fmt.money(avg, cents: false)) a month when you go") {
            MonthlyLineChart(points: points, height: 150, area: true, title: "Spending by month")
        }
    }
}

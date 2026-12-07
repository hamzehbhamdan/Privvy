import MoneyCore
import SwiftUI

struct SpendingTransactionsSection: View {
    @Environment(AppModel.self) private var app
    let query: String
    @State private var category: CategoryID?
    @State private var account: String?
    @State private var month: MonthKey?
    @State private var limit = 60
    @State private var editing: Transaction?

    private var q: String { query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    var body: some View {
        let ins = app.insights
        let filtered = filteredRows(ins)
        let shown = Array(filtered.prefix(limit))
        VStack(alignment: .leading, spacing: Theme.gap) {
            filterBar(ins)
            Card("Transactions", warning: filtered.isEmpty ? nil : "\(filtered.count)") {
                if filtered.isEmpty {
                    Text(q.isEmpty && category == nil && account == nil && month == nil
                         ? "No transactions yet." : "Nothing matches these filters.")
                        .font(Typography.sub).foregroundStyle(Theme.muted)
                } else {
                    SpendingGroupedRows(rows: shown.map { ($0.txn, $0.flow) }, today: ins.today) { editing = $0 }
                    if filtered.count > shown.count {
                        Button("Show more") { limit += 60 }.buttonStyle(.pillGhost).frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .sheet(item: $editing) { SpendingEditSheet(txn: $0) }
        .onChange(of: query) { limit = 60 }
    }

    private func filteredRows(_ ins: Insights) -> [ClassifiedTransaction] {
        let needle = q
        let rows = ins.summary.rows.filter { r in
            if let category, r.categoryID != category { return false }
            if let account, r.txn.accountID != account { return false }
            if let month, r.txn.day.monthKey != month { return false }
            if !needle.isEmpty {
                let hay = "\(r.txn.displayMerchant) \(r.txn.name) \(r.txn.note ?? "") \(ins.category(r.categoryID).name)".lowercased()
                if !hay.contains(needle) { return false }
            }
            return true
        }
        return rows.sorted { ($0.txn.day, $0.txn.id) > ($1.txn.day, $1.txn.id) }
    }

    private func filterBar(_ ins: Insights) -> some View {
        let cats = ins.ledger.categories.sorted { $0.sortOrder < $1.sortOrder }
        let accounts = ins.ledger.accounts.filter { !$0.isHidden }
        let months = (0..<14).map { ins.currentMonth.adding(months: -$0) }
        let active = category != nil || account != nil || month != nil
        return ScrollView(.horizontal) {
            HStack(spacing: 8) {
                SpendingChip(label: category.map { ins.category($0).name } ?? "Category", active: category != nil) {
                    Button("All categories") { category = nil; limit = 60 }
                    ForEach(cats) { c in Button(c.name) { category = c.id; limit = 60 } }
                }
                SpendingChip(label: account.map { ins.accountName($0) } ?? "Account", active: account != nil) {
                    Button("All accounts") { account = nil; limit = 60 }
                    ForEach(accounts) { a in Button(a.displayName) { account = a.id; limit = 60 } }
                }
                SpendingChip(label: month.map { "\(Fmt.monthNames[$0.month - 1]) \($0.year)" } ?? "Month", active: month != nil) {
                    Button("All months") { month = nil; limit = 60 }
                    ForEach(months, id: \.self) { m in Button(Fmt.month(m)) { month = m; limit = 60 } }
                }
                if active {
                    Button("Clear") { category = nil; account = nil; month = nil; limit = 60 }
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.muted)
                        .padding(.horizontal, 6)
                }
            }
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
    }
}

import MoneyCore
import SwiftUI

struct SpendingTransactionsSection: View {
    enum Mode: Hashable { case transactions, merchants }

    @Environment(AppModel.self) private var app
    let query: String
    let smart: SmartSearchState
    @State private var mode: Mode = .transactions
    @State private var category: CategoryID?
    @State private var account: String?
    @State private var month: MonthKey?
    @State private var limit = 60
    @State private var editing: Transaction?

    private var q: String { query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    var body: some View {
        let ins = app.insights
        VStack(alignment: .leading, spacing: Theme.gap) {
            HStack {
                SegmentedTrack(options: [(Mode.transactions, "Transactions"), (Mode.merchants, "Merchants")], selection: $mode)
                Spacer(minLength: 0)
            }
            switch mode {
            case .transactions:
                smartBanner(ins)
                filterBar(ins)
                if !smart.interpreting { transactionsCard(ins) }
            case .merchants:
                merchantsCard
            }
        }
        .sheet(item: $editing) { SpendingEditSheet(txn: $0) }
        .onChange(of: query) { limit = 60 }
        .onChange(of: mode) { limit = 60 }
    }

    // MARK: Transactions

    private func transactionsCard(_ ins: Insights) -> some View {
        let result = filteredRows(ins)
        let shown = Array(result.rows.prefix(limit))
        let anyFilter = !q.isEmpty || category != nil || account != nil || month != nil
        return Card("Transactions", warning: result.rows.isEmpty ? nil : "\(result.count)") {
            if result.rows.isEmpty {
                Text(anyFilter ? "Nothing matches this search." : "No transactions yet.")
                    .font(Typography.sub).foregroundStyle(Theme.muted)
            } else {
                if smart.query != nil || anyFilter {
                    Text(totalsLine(result)).font(Typography.sub).foregroundStyle(Theme.muted)
                }
                SpendingGroupedRows(rows: shown.map { ($0.txn, $0.flow) }, today: ins.today) { editing = $0 }
                if result.count > shown.count {
                    Button("Show more") { limit += 60 }.buttonStyle(.pillGhost).frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func totalsLine(_ r: TransactionSearchResult) -> String {
        var parts = ["\(r.count) transaction\(r.count == 1 ? "" : "s")"]
        if r.spendingCents != 0 { parts.append("\(Fmt.money(r.spendingCents)) spent") }
        if r.incomeCents != 0 { parts.append("\(Fmt.money(r.incomeCents)) in") }
        return parts.joined(separator: " · ")
    }

    private func filteredRows(_ ins: Insights) -> TransactionSearchResult {
        var query = smart.query ?? TransactionQuery(text: q)
        if let category { query.categoryIDs = query.categoryIDs.isEmpty ? [category] : query.categoryIDs.filter { $0 == category } }
        if let account { query.accountIDs = query.accountIDs.isEmpty ? [account] : query.accountIDs.filter { $0 == account } }
        var result = TransactionSearch.run(query, rows: ins.summary.rows, today: ins.today) { ins.category($0).name }
        if let month {
            result = TransactionSearch.run(TransactionQuery(period: .month(month)), rows: result.rows, today: ins.today) {
                ins.category($0).name
            }
        }
        return result
    }

    /// Shows how a typed sentence was understood, as removable chips. Before searching, offers to understand it.
    @ViewBuilder
    private func smartBanner(_ ins: Insights) -> some View {
        if smart.interpreting {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(AIAvailability.isAvailable ? "Apple Intelligence is reading your search…" : "Reading your search…")
                    .font(Typography.sub).foregroundStyle(Theme.muted)
            }
        } else if let query = smart.query {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 5) {
                    if smart.usedModel { Image(systemName: "sparkles").foregroundStyle(Theme.accent) }
                    Text(smart.usedModel ? "Understood by Apple Intelligence" : "Understood as")
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.muted)
                }
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        let chips = SmartChip.chips(for: query, insights: ins)
                        if chips.isEmpty {
                            Text("Everything").font(Typography.sub).foregroundStyle(Theme.muted)
                        }
                        ForEach(chips) { chip in
                            Button {
                                withAnimation(.snappy) { smart.query = chip.remove(query) }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(chip.label).lineLimit(1)
                                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                                }
                                .font(.system(size: 13, weight: .medium))
                                .padding(.horizontal, 10).frame(height: 28)
                                .foregroundStyle(Theme.accent)
                                .background(Theme.accentSoft, in: .capsule)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove \(chip.label)")
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        } else if q.split(separator: " ").count >= 2 {
            Button {
                Task { await smart.interpret(query, insights: ins) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: AIAvailability.isAvailable ? "sparkles" : "magnifyingglass")
                    Text("Search for \u{201C}\(query.trimmingCharacters(in: .whitespaces))\u{201D}")
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "return").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.faint)
                }
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 14).frame(height: 40)
                .background(Theme.card, in: .rect(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.control))
            }
            .buttonStyle(.plain)
        }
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

    // MARK: Merchants

    private var merchantsCard: some View {
        let ins = app.insights
        let found = MerchantDirectory.search(app.merchants, text: q)
        let shown = Array(found.prefix(limit))
        return Card("Merchants", warning: found.isEmpty ? nil : "\(found.count)",
                    info: "Every place you've spent or been paid, with all-time totals. Tap one to see its history or always put it in a category.") {
            if found.isEmpty {
                Text(q.isEmpty ? "No merchants yet." : "No merchant matches \u{201C}\(q)\u{201D}.")
                    .font(Typography.sub).foregroundStyle(Theme.muted)
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(shown) { m in
                        NavigationLink(value: SpendingRoute.merchant(m.id)) {
                            MerchantRow(merchant: m, category: ins.category(m.categoryID), today: ins.today)
                        }
                        .buttonStyle(.plain)
                        Divider().overlay(Theme.line)
                    }
                }
                if found.count > shown.count {
                    Button("Show more") { limit += 60 }.buttonStyle(.pillGhost).frame(maxWidth: .infinity)
                }
            }
        }
    }
}

struct MerchantRow: View {
    let merchant: MerchantSummary
    let category: MoneyCore.Category
    let today: DayKey

    var body: some View {
        HStack(spacing: 12) {
            InitialDot(name: merchant.name, color: category.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(merchant.name).font(Typography.body).foregroundStyle(Theme.ink).lineLimit(1)
                Text("\(category.name) · \(merchant.count) · last \(Fmt.relative(merchant.lastDay, today: today))")
                    .font(Typography.sub).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(Fmt.money(merchant.incomeCents > merchant.spendingCents ? merchant.incomeCents : merchant.spendingCents, cents: false))
                .font(.system(size: 15, weight: .medium)).monospacedDigit()
                .foregroundStyle(merchant.incomeCents > merchant.spendingCents ? Theme.accent : Theme.ink)
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.faint)
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

/// One removable piece of an understood search.
struct SmartChip: Identifiable {
    let id: String
    let label: String
    let remove: (TransactionQuery) -> TransactionQuery

    @MainActor
    static func chips(for q: TransactionQuery, insights: Insights) -> [SmartChip] {
        var out: [SmartChip] = []
        if !q.text.isEmpty {
            out.append(SmartChip(id: "text", label: "\u{201C}\(q.text)\u{201D}") { var n = $0; n.text = ""; return n })
        }
        for c in q.categoryIDs {
            out.append(SmartChip(id: "cat-\(c.rawValue)", label: insights.category(c).name) {
                var n = $0; n.categoryIDs.removeAll { $0 == c }; return n
            })
        }
        if !q.accountIDs.isEmpty {
            let names = q.accountIDs.map { insights.accountName($0) }.joined(separator: ", ")
            out.append(SmartChip(id: "acct", label: names) { var n = $0; n.accountIDs = []; return n })
        }
        if q.minCents != nil || q.maxCents != nil {
            let label: String
            switch (q.minCents, q.maxCents) {
            case let (lo?, hi?) where lo == hi: label = Fmt.money(lo)
            case let (lo?, hi?): label = "\(Fmt.money(lo)) to \(Fmt.money(hi))"
            case let (lo?, nil): label = lo % 100 == 1 ? "Over \(Fmt.money(lo - 1, cents: false))" : "\(Fmt.money(lo)) or more"
            case let (nil, hi?): label = hi % 100 == 99 ? "Under \(Fmt.money(hi + 1, cents: false))" : "Up to \(Fmt.money(hi))"
            default: label = ""
            }
            out.append(SmartChip(id: "amount", label: label) { var n = $0; n.minCents = nil; n.maxCents = nil; return n })
        }
        if let p = q.period {
            out.append(SmartChip(id: "period", label: p.label(today: insights.today)) { var n = $0; n.period = nil; return n })
        }
        if q.direction != .any {
            let label = switch q.direction {
            case .spending: "Spending"
            case .income: "Income"
            case .refunds: "Refunds"
            case .any: ""
            }
            out.append(SmartChip(id: "dir", label: label) { var n = $0; n.direction = .any; return n })
        }
        return out
    }
}

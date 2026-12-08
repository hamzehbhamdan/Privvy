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
    /// The search text after a short pause in typing, so a long list isn't searched on every keystroke.
    @State private var settledQuery = ""
    @State private var searchMemo = Memo<SearchKey, TransactionSearchResult>()

    /// Everything a search result depends on. `limit` is left out on purpose: "Show more" only shows more of it.
    private struct SearchKey: Equatable {
        var text: String
        var smart: TransactionQuery?
        var category: CategoryID?
        var account: String?
        var month: MonthKey?
        var data: InsightsStamp
    }

    init(query: String, smart: SmartSearchState) {
        self.query = query
        self.smart = smart
        _settledQuery = State(initialValue: query)
    }

    private func clean(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    /// What the list searches for: the typed text, once typing has paused.
    private var q: String { clean(settledQuery) }
    /// What the banner and button react to: the typed text right away.
    private var typed: String { clean(query) }

    var body: some View {
        let ins = app.insights
        // View and filters live in one menu on the card, so the list starts high on the page.
        VStack(alignment: .leading, spacing: Theme.gap) {
            switch mode {
            case .transactions:
                smartBanner(ins)
                if !smart.interpreting { transactionsCard(ins) }
            case .merchants:
                merchantsCard
            }
        }
        .sheet(item: $editing) { SpendingEditSheet(txn: $0).macSheet(width: 460, height: 620) }
        .onChange(of: query) { limit = 60 }
        .task(id: query) {
            // Clearing the field shows everything again at once; typing waits for a pause.
            if clean(query).isEmpty { settledQuery = query; return }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            settledQuery = query
        }
        .onChange(of: mode) { limit = 60 }
        .onChange(of: category) { limit = 60 }
        .onChange(of: account) { limit = 60 }
        .onChange(of: month) { limit = 60 }
    }

    // MARK: Transactions

    private func transactionsCard(_ ins: Insights) -> some View {
        let result = filteredRows(ins)
        let shown = Array(result.rows.prefix(limit))
        let anyFilter = !q.isEmpty || category != nil || account != nil || month != nil
        return Card("Transactions", warning: result.rows.isEmpty ? nil : "\(result.count)") {
            optionsMenu(ins)
        } content: {
            activeFilters(ins)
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

    /// One search over rows from visible, counted accounts, remembered until the text, a filter or the data changes.
    private func filteredRows(_ ins: Insights) -> TransactionSearchResult {
        let key = SearchKey(text: q, smart: smart.query, category: category, account: account, month: month, data: app.stamp)
        return searchMemo.get(key) {
            var query = smart.query ?? TransactionQuery(text: q)
            if let category { query.categoryIDs = query.categoryIDs.isEmpty ? [category] : query.categoryIDs.filter { $0 == category } }
            if let account { query.accountIDs = query.accountIDs.isEmpty ? [account] : query.accountIDs.filter { $0 == account } }
            var rows = ins.countedRows
            // The month filter narrows the rows first, so the text search only reads that month.
            if let month {
                // A month that hasn't started has no rows.
                let days = QueryPeriod.month(month).range(today: ins.today)
                rows = days.map { d in rows.filter { d.contains($0.txn.day) } } ?? []
            }
            return TransactionSearch.run(query, rows: rows, today: ins.today) { ins.category($0).name }
        }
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
                            RemovableChip(label: chip.label) { smart.query = chip.remove(query) }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        } else if typed.split(separator: " ").count >= 2 {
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

    private var activeCount: Int { [category != nil, account != nil, month != nil].filter { $0 }.count }

    /// One compact button for what the list shows and how it is filtered.
    private func optionsMenu(_ ins: Insights) -> some View {
        let cats = ins.ledger.categories.sorted { $0.sortOrder < $1.sortOrder }
        let skip = ins.uncountedAccountIDs
        let accounts = ins.ledger.accounts.filter { !skip.contains($0.id) }
        let months = (0..<14).map { ins.currentMonth.adding(months: -$0) }
        let active = mode == .transactions ? activeCount : 0
        return Menu {
            Picker("Show", selection: $mode) {
                Label("Transactions", systemImage: "list.bullet").tag(Mode.transactions)
                Label("Merchants", systemImage: "storefront").tag(Mode.merchants)
            }
            .pickerStyle(.inline)
            if mode == .transactions {
                Section("Filter") {
                    Picker(selection: $category) {
                        Text("All categories").tag(CategoryID?.none)
                        ForEach(cats) { c in Text(c.name).tag(Optional(c.id)) }
                    } label: { Label("Category", systemImage: "tag") }
                    .pickerStyle(.menu)
                    Picker(selection: $account) {
                        Text("All accounts").tag(String?.none)
                        ForEach(accounts) { a in Text(a.displayName).tag(Optional(a.id)) }
                    } label: { Label("Account", systemImage: "creditcard") }
                    .pickerStyle(.menu)
                    Picker(selection: $month) {
                        Text("All months").tag(MonthKey?.none)
                        ForEach(months, id: \.self) { m in Text(Fmt.month(m)).tag(Optional(m)) }
                    } label: { Label("Month", systemImage: "calendar") }
                    .pickerStyle(.menu)
                    if active > 0 {
                        Button("Clear filters", systemImage: "xmark.circle") { category = nil; account = nil; month = nil }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "line.3.horizontal.decrease")
                if active > 0 { Text("\(active)").monospacedDigit() }
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(active > 0 ? .white : Theme.accent)
            .padding(.horizontal, 10).frame(height: 28)
            .background(active > 0 ? Theme.accent : Theme.accentSoft, in: .capsule)
        }
        .accessibilityLabel(active > 0 ? "Show and filter, \(active) filter\(active == 1 ? "" : "s") on" : "Show and filter")
    }

    /// Filters in use, each removable. Nothing shows when no filter is on.
    @ViewBuilder
    private func activeFilters(_ ins: Insights) -> some View {
        if activeCount > 0 {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    if let category { RemovableChip(label: ins.category(category).name) { self.category = nil } }
                    if let account { RemovableChip(label: ins.accountName(account)) { self.account = nil } }
                    if let month { RemovableChip(label: Fmt.month(month)) { self.month = nil } }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    // MARK: Merchants

    private var merchantsCard: some View {
        let ins = app.insights
        let found = MerchantDirectory.search(app.merchants, text: q)
        let shown = Array(found.prefix(limit))
        return Card("Merchants", warning: found.isEmpty ? nil : "\(found.count)",
                    info: "Every place you've spent or been paid, with all-time totals. \(Device.Tap) one to see its history or always put it in a category.") {
            optionsMenu(ins)
        } content: {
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

/// A filter shown as a small capsule; tapping removes it.
struct RemovableChip: View {
    let label: String
    let remove: () -> Void

    var body: some View {
        Button {
            withAnimation(.snappy) { remove() }
        } label: {
            HStack(spacing: 4) {
                Text(label).lineLimit(1)
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
            }
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 10).frame(height: 28)
            .foregroundStyle(Theme.accent)
            .background(Theme.accentSoft, in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Remove \(label)")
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

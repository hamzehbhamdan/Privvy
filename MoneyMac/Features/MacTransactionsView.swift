import AppKit
import MoneyCore
import SwiftUI

/// Transactions on the Mac: a sortable table you can search, filter, multi-select (to total any rows) and edit from
/// a right-click. Same search and filters as the iPhone list, including searches Apple Intelligence understands.
struct MacTransactionsView: View {
    enum Mode: Hashable { case transactions, merchants }

    @Environment(AppModel.self) private var app
    @Environment(MacRouter.self) private var router
    @State private var mode: Mode = .transactions
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var settledQuery = ""
    @State private var smart = SmartSearchState()
    @State private var category: CategoryID?
    @State private var account: String?
    @State private var month: MonthKey?
    @State private var selection = Set<String>()
    @State private var sortOrder = [KeyPathComparator(\MacTxnRow.date, order: .reverse)]
    @State private var merchantSort = [KeyPathComparator(\MacMerchantRow.total, order: .reverse)]
    @State private var editing: Transaction?
    @State private var searchMemo = Memo<SearchKey, TransactionSearchResult>()

    private struct SearchKey: Equatable {
        var text: String
        var smart: TransactionQuery?
        var category: CategoryID?
        var account: String?
        var month: MonthKey?
        var data: InsightsStamp
    }

    private func clean(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    var body: some View {
        let ins = app.insights
        let result = filteredRows(ins)
        VStack(alignment: .leading, spacing: 0) {
            header(ins, result: result)
                .padding(.horizontal, 28).padding(.top, 14).padding(.bottom, 14)
            Group {
                switch mode {
                case .transactions: transactionsTable(ins, result: result)
                case .merchants: merchantsTable(ins)
                }
            }
            .background(Theme.card, in: .rect(cornerRadius: Theme.cardRadius))
            .clipShape(.rect(cornerRadius: Theme.cardRadius))
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).stroke(Theme.ink.opacity(0.06)))
            .shadow(color: Theme.ink.opacity(0.04), radius: 10, y: 4)
            .padding(.horizontal, 28).padding(.bottom, 24)
        }
        .background(Theme.page)
        .navigationTitle("Transactions")
        .onChange(of: query) { if query != smart.sourceText { smart.clear() } }
        .task(id: query) {
            if clean(query).isEmpty { settledQuery = query; return }
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            settledQuery = query
        }
        .onChange(of: mode) { selection = [] }
        .sheet(item: $editing) { SpendingEditSheet(txn: $0).macSheet(width: 460, height: 640) }
        .navigationDestination(for: SpendingRoute.self) { route in
            switch route {
            case .merchant(let key): MerchantDetailView(merchant: key)
            case .bill(let id): BillDetailView(id: id)
            case .rules: RulesView()
            case .review: AIReviewView()
            }
        }
    }

    // MARK: Header

    private func header(_ ins: Insights, result: TransactionSearchResult) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text("Transactions").font(Typography.title(30)).foregroundStyle(Theme.ink)
                Spacer(minLength: 12)
                // In the page rather than the toolbar: a toolbar search field brings its own spacer and would pull
                // the window's Sync and Ask buttons off the trailing edge on this one page.
                MacSearchField(text: $query, prompt: "Search, or try \u{201C}coffee over $5 last month\u{201D}",
                               focused: $searchFocused) {
                    Task { await smart.interpret(query, insights: app.insights) }
                }
                .frame(width: 330)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                Picker("Show", selection: $mode) {
                    Text("Transactions").tag(Mode.transactions)
                    Text("Merchants").tag(Mode.merchants)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            if mode == .transactions {
                HStack(spacing: 8) {
                    filterMenus(ins)
                    Spacer(minLength: 12)
                    Text(summaryLine(ins, result: result))
                        .font(Typography.sub).foregroundStyle(Theme.muted).monospacedDigit()
                        .lineLimit(1)
                        .contentTransition(.numericText())
                }
                smartBanner(ins)
            }
        }
    }

    private func filterMenus(_ ins: Insights) -> some View {
        let cats = ins.ledger.categories.sorted { $0.sortOrder < $1.sortOrder }
        let skip = ins.uncountedAccountIDs
        let accounts = ins.ledger.accounts.filter { !skip.contains($0.id) }
        let months = (0..<14).map { ins.currentMonth.adding(months: -$0) }
        return HStack(spacing: 8) {
            MacFilterMenu(title: category.map { ins.category($0).name } ?? "All categories", active: category != nil) {
                Picker("Category", selection: $category) {
                    Text("All categories").tag(CategoryID?.none)
                    Divider()
                    ForEach(cats) { c in Text(c.name).tag(Optional(c.id)) }
                }
                .pickerStyle(.inline)
            }
            MacFilterMenu(title: account.map { ins.accountName($0) } ?? "All accounts", active: account != nil) {
                Picker("Account", selection: $account) {
                    Text("All accounts").tag(String?.none)
                    Divider()
                    ForEach(accounts) { a in Text(a.displayName).tag(Optional(a.id)) }
                }
                .pickerStyle(.inline)
            }
            MacFilterMenu(title: month.map { Fmt.month($0) } ?? "All months", active: month != nil) {
                Picker("Month", selection: $month) {
                    Text("All months").tag(MonthKey?.none)
                    Divider()
                    ForEach(months, id: \.self) { m in Text(Fmt.month(m)).tag(Optional(m)) }
                }
                .pickerStyle(.inline)
            }
            if category != nil || account != nil || month != nil {
                Button("Clear") { category = nil; account = nil; month = nil }
                    .buttonStyle(.plain)
                    .font(Typography.sub).foregroundStyle(Theme.accent)
            }
        }
    }

    /// The count and totals of what's listed, or of the selected rows when more than one is selected.
    private func summaryLine(_ ins: Insights, result: TransactionSearchResult) -> String {
        if selection.count > 1 {
            let rows = result.rows.filter { selection.contains($0.txn.id) }
            let total = TransactionSearch.run(TransactionQuery(text: ""), rows: rows, today: ins.today) { ins.category($0).name }
            return describe(total, noun: "selected")
        }
        return describe(result, noun: nil)
    }

    private func describe(_ r: TransactionSearchResult, noun: String?) -> String {
        var parts = [noun.map { "\(r.count) \($0)" } ?? "\(r.count) transaction\(r.count == 1 ? "" : "s")"]
        if r.spendingCents != 0 { parts.append("\(Fmt.money(r.spendingCents)) spent") }
        if r.incomeCents != 0 { parts.append("\(Fmt.money(r.incomeCents)) in") }
        return parts.joined(separator: " · ")
    }

    /// How a typed sentence was understood, as removable chips; before that, how to ask for it.
    @ViewBuilder
    private func smartBanner(_ ins: Insights) -> some View {
        if smart.interpreting {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(AIAvailability.isAvailable ? "Apple Intelligence is reading your search…" : "Reading your search…")
            }
            .font(Typography.sub).foregroundStyle(Theme.muted)
        } else if let q = smart.query {
            HStack(spacing: 6) {
                if smart.usedModel { Image(systemName: "sparkles").foregroundStyle(Theme.accent) }
                Text(smart.usedModel ? "Understood by Apple Intelligence:" : "Understood as:")
                    .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.muted)
                let chips = SmartChip.chips(for: q, insights: ins)
                if chips.isEmpty { Text("everything").font(Typography.sub).foregroundStyle(Theme.muted) }
                ForEach(chips) { chip in
                    RemovableChip(label: chip.label) { smart.query = chip.remove(q) }
                }
            }
        } else if clean(query).split(separator: " ").count >= 2 {
            HStack(spacing: 6) {
                Image(systemName: AIAvailability.isAvailable ? "sparkles" : "magnifyingglass")
                Text("Press Return to search for \u{201C}\(query.trimmingCharacters(in: .whitespaces))\u{201D} by meaning: amounts, dates and categories.")
                    .lineLimit(1)
            }
            .font(Typography.sub).foregroundStyle(Theme.accent)
        }
    }

    // MARK: Transactions table

    private func filteredRows(_ ins: Insights) -> TransactionSearchResult {
        let key = SearchKey(text: clean(settledQuery), smart: smart.query, category: category, account: account, month: month, data: app.stamp)
        return searchMemo.get(key) {
            var q = smart.query ?? TransactionQuery(text: clean(settledQuery))
            if let category { q.categoryIDs = q.categoryIDs.isEmpty ? [category] : q.categoryIDs.filter { $0 == category } }
            if let account { q.accountIDs = q.accountIDs.isEmpty ? [account] : q.accountIDs.filter { $0 == account } }
            var rows = ins.countedRows
            if let month {
                let days = QueryPeriod.month(month).range(today: ins.today)
                rows = days.map { d in rows.filter { d.contains($0.txn.day) } } ?? []
            }
            return TransactionSearch.run(q, rows: rows, today: ins.today) { ins.category($0).name }
        }
    }

    @ViewBuilder
    private func transactionsTable(_ ins: Insights, result: TransactionSearchResult) -> some View {
        let rows = result.rows.map { MacTxnRow($0, ins: ins) }.sorted(using: sortOrder)
        if rows.isEmpty {
            ContentUnavailableView(query.isEmpty && category == nil && account == nil && month == nil
                                   ? "No transactions yet" : "Nothing matches",
                                   systemImage: "list.bullet.rectangle",
                                   description: Text(query.isEmpty ? "Import a statement or link an account to see transactions here."
                                                     : "Try fewer words, or clear the filters."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Table(rows, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("Date", value: \.date) { r in
                    Text(r.dateText).foregroundStyle(Theme.muted).monospacedDigit()
                }
                .width(min: 64, ideal: 78, max: 110)
                TableColumn("Merchant", value: \.merchant) { r in
                    HStack(spacing: 8) {
                        Circle().fill(r.categoryColor).frame(width: 8, height: 8)
                        Text(r.merchant).foregroundStyle(Theme.ink).lineLimit(1)
                        if r.hasNote {
                            Image(systemName: "note.text").font(.system(size: 10)).foregroundStyle(Theme.faint)
                                .help(r.txn.note ?? "")
                        }
                        ForEach(r.tags, id: \.self) { t in
                            Text(t).font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(t == "Possible duplicate" ? Theme.amber : Theme.muted)
                                .padding(.horizontal, 6).padding(.vertical, 1.5)
                                .background(t == "Possible duplicate" ? Theme.amberSoft : Theme.fill, in: .capsule)
                        }
                    }
                }
                .width(min: 180, ideal: 300)
                TableColumn("Category", value: \.category) { r in
                    Text(r.category).foregroundStyle(Theme.ink).lineLimit(1)
                }
                .width(min: 100, ideal: 150, max: 220)
                TableColumn("Account", value: \.account) { r in
                    Text(r.account).foregroundStyle(Theme.muted).lineLimit(1)
                }
                .width(min: 100, ideal: 170, max: 260)
                TableColumn("Amount", value: \.amount) { r in
                    Text(r.amountText)
                        .font(.system(size: 13, weight: .medium)).monospacedDigit()
                        .foregroundStyle(r.isIn ? Theme.accent : Theme.ink)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 80, ideal: 104, max: 140)
                .alignment(.trailing)
            }
            .tableStyle(.inset(alternatesRowBackgrounds: true))
            .scrollContentBackground(.hidden)
            .contextMenu(forSelectionType: String.self) { ids in
                contextMenu(ids, rows: rows, ins: ins)
            } primaryAction: { ids in
                if let id = ids.first, let r = rows.first(where: { $0.id == id }) { editing = r.txn }
            }
            .onKeyPress(.return) {
                guard selection.count == 1, let id = selection.first, let r = rows.first(where: { $0.id == id }) else { return .ignored }
                editing = r.txn
                return .handled
            }
        }
    }

    @ViewBuilder
    private func contextMenu(_ ids: Set<String>, rows: [MacTxnRow], ins: Insights) -> some View {
        let picked = rows.filter { ids.contains($0.id) }
        if let first = picked.first {
            if picked.count == 1 {
                Button("Edit…") { editing = first.txn }
                NavigationLink("Show All from \(first.merchant)", value: SpendingRoute.merchant(MerchantNormalizer.normalize(first.txn)))
                Divider()
            }
            Menu(picked.count == 1 ? "Category" : "Category for \(picked.count) Transactions") {
                ForEach(ins.ledger.categories.sorted { $0.sortOrder < $1.sortOrder }) { c in
                    Button(c.name) {
                        let txns = picked.map(\.txn)
                        Task { for t in txns { await app.saveTransactionEdit(t, category: c.id, note: nil, always: false) } }
                    }
                }
            }
            Divider()
            Button(picked.count == 1 ? "Copy Amount" : "Copy Total") {
                let cents = picked.reduce(Cents(0)) { $0 + $1.txn.amountCents }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(Fmt.money(abs(cents)), forType: .string)
            }
        }
    }

    // MARK: Merchants table

    @ViewBuilder
    private func merchantsTable(_ ins: Insights) -> some View {
        let found = MerchantDirectory.search(app.merchants, text: clean(settledQuery))
        let rows = found.map { MacMerchantRow($0, ins: ins) }.sorted(using: merchantSort)
        if rows.isEmpty {
            ContentUnavailableView(query.isEmpty ? "No merchants yet" : "No merchant matches",
                                   systemImage: "storefront")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Table(rows, sortOrder: $merchantSort) {
                TableColumn("Merchant", value: \.name) { r in
                    HStack(spacing: 8) {
                        Circle().fill(r.color).frame(width: 8, height: 8)
                        Text(r.name).foregroundStyle(Theme.ink)
                    }
                }
                .width(min: 180, ideal: 280)
                TableColumn("Category", value: \.category) { r in Text(r.category) }
                    .width(min: 100, ideal: 150)
                TableColumn("Times", value: \.count) { r in Text("\(r.count)").monospacedDigit().foregroundStyle(Theme.muted) }
                    .width(min: 50, ideal: 60, max: 80)
                    .alignment(.trailing)
                TableColumn("Last", value: \.last) { r in Text(r.lastText).foregroundStyle(Theme.muted) }
                    .width(min: 70, ideal: 90, max: 120)
                TableColumn("Total", value: \.total) { r in
                    Text(r.totalText).font(.system(size: 13, weight: .medium)).monospacedDigit()
                        .foregroundStyle(r.isIncome ? Theme.accent : Theme.ink)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 80, ideal: 110, max: 150)
                .alignment(.trailing)
            }
            .tableStyle(.inset(alternatesRowBackgrounds: true))
            .scrollContentBackground(.hidden)
            .contextMenu(forSelectionType: String.self) { ids in
                if let id = ids.first { NavigationLink("Show History", value: SpendingRoute.merchant(id)) }
            } primaryAction: { ids in
                if let id = ids.first { router.path.append(SpendingRoute.merchant(id)) }
            }
        }
    }
}

/// A filter as a compact pop-up: gray when off, accent when on.
private struct MacFilterMenu<Content: View>: View {
    let title: String
    let active: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        Menu {
            content()
        } label: {
            Text(title).lineLimit(1)
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .tint(active ? Theme.accent : nil)
        .fixedSize()
    }
}

/// One table row, with every column's sort key worked out once.
struct MacTxnRow: Identifiable {
    let txn: Transaction
    let id: String
    let date: Int
    let dateText: String
    let merchant: String
    let category: String
    let categoryColor: Color
    let account: String
    /// Signed for sorting: money out positive, money in negative.
    let amount: Cents
    let amountText: String
    let isIn: Bool
    let hasNote: Bool
    let tags: [String]

    @MainActor
    init(_ row: ClassifiedTransaction, ins: Insights) {
        let t = row.txn
        txn = t
        id = t.id
        date = t.day.raw
        dateText = t.day.year == ins.today.year ? Fmt.short(t.day) : "\(Fmt.short(t.day)), \(t.day.year)"
        merchant = t.displayMerchant
        let cat = ins.category(t.userCategoryID ?? t.categoryID)
        category = cat.name
        categoryColor = cat.color
        account = ins.accountName(t.accountID)
        amount = t.amountCents
        isIn = t.amountCents < 0
        amountText = isIn ? Fmt.money(-t.amountCents, signed: true) : Fmt.money(t.amountCents)
        hasNote = !(t.note ?? "").isEmpty
        var tags: [String] = []
        if t.pending { tags.append("Pending") }
        if t.possibleDuplicate { tags.append("Possible duplicate") }
        switch row.flow {
        case .internalTransfer: tags.append("Transfer")
        case .cardPayment: tags.append("Card payment")
        case .movedOut: tags.append("Moved out")
        case .movedIn: tags.append("Moved in")
        default: break
        }
        self.tags = tags
    }
}

struct MacMerchantRow: Identifiable {
    let id: String
    let name: String
    let category: String
    let color: Color
    let count: Int
    let last: Int
    let lastText: String
    let total: Cents
    let totalText: String
    let isIncome: Bool

    @MainActor
    init(_ m: MerchantSummary, ins: Insights) {
        id = m.id
        name = m.name
        let cat = ins.category(m.categoryID)
        category = cat.name
        color = cat.color
        count = m.count
        last = m.lastDay.raw
        lastText = Fmt.relative(m.lastDay, today: ins.today)
        isIncome = m.incomeCents > m.spendingCents
        total = isIncome ? m.incomeCents : m.spendingCents
        totalText = Fmt.money(total, cents: false)
    }
}

/// A search field drawn like the app's cards. ⌘F focuses it, Return submits, Escape clears.
struct MacSearchField: View {
    @Binding var text: String
    let prompt: String
    var focused: FocusState<Bool>.Binding
    let submit: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.muted)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused(focused)
                .onSubmit(submit)
                .onExitCommand { text = ""; focused.wrappedValue = false }
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.faint)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10).frame(height: 30)
        .background(Theme.card, in: .rect(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(focused.wrappedValue ? Theme.accent.opacity(0.6) : Theme.ink.opacity(0.1)))
        .background {
            // ⌘F, as in every Mac app with a search field.
            Button("Find") { focused.wrappedValue = true }
                .keyboardShortcut("f")
                .hidden()
        }
    }
}

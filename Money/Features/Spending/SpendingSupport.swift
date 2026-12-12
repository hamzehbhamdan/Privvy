import MoneyCore
import SwiftUI

/// Local noon on a calendar day, for chart axes (avoids UTC off-by-one in the device time zone).
func spendingDate(_ d: DayKey) -> Date {
    Calendar.current.date(from: DateComponents(year: d.year, month: d.month, day: d.day, hour: 12)) ?? Date()
}

/// Rows grouped by day, keeping the incoming order.
func spendingGroupByDay<T>(_ items: [T], day: (T) -> DayKey) -> [(day: DayKey, items: [T])] {
    var out: [(day: DayKey, items: [T])] = []
    for item in items {
        let d = day(item)
        if let last = out.last, last.day == d { out[out.count - 1].items.append(item) } else { out.append((d, [item])) }
    }
    return out
}

/// Monthly cost of a recurring charge (display helper; same factors as `Insights.recurringMonthlyByCategory`).
func spendingMonthlyCents(_ s: RecurringStream) -> Cents {
    switch s.cadence {
    case .weekly: s.typicalCents * 52 / 12
    case .biweekly: s.typicalCents * 26 / 12
    case .semimonthly: s.typicalCents * 2
    case .quarterly: s.typicalCents / 3
    case .yearly: s.typicalCents / 12
    case .monthly, .unknown: s.typicalCents
    }
}

/// A figure under a bill or merchant's name: a small label over the value.
func spendingStat(_ label: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
        Text(label).font(Typography.tiny).foregroundStyle(Theme.muted)
        Text(value).font(.system(size: 15, weight: .medium)).monospacedDigit().foregroundStyle(Theme.ink)
    }
}

/// Day heading for a list: "Today, Dec 7", or "Friday, Dec 4" (with the year when it isn't this year).
func spendingDayTitle(_ d: DayKey, today: DayKey) -> String {
    let rel = Fmt.relative(d, today: today)
    return rel == Fmt.short(d) ? Fmt.longDated(d, today: today) : "\(rel), \(Fmt.short(d))"
}

/// An account as a row subtitle wants it, widest to narrowest: "Granite Card ••1234", then "Granite Card".
func spendingAccountWordings(_ ins: Insights, _ accountID: String) -> [String] {
    guard let a = ins.ledger.account(accountID) else { return ["Account"] }
    return [a.displayName, a.name]
}

/// One transaction row: category-colored initial, tags, amount. Money in is shown with a plus in accent.
struct SpendingTxnRow: View {
    @Environment(AppModel.self) private var app
    let txn: Transaction
    var flow: FlowClass? = nil
    var showCategory = true

    var body: some View {
        let ins = app.insights
        let cat = ins.category(txn.effectiveCategoryID)
        let isIn = txn.amountCents < 0
        HStack(spacing: 12) {
            InitialDot(name: txn.displayMerchant, color: cat.color)
            VStack(alignment: .leading, spacing: 3) {
                Text(txn.displayMerchant)
                    .font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                FittingText(subtitleVariants(ins, cat.name))
                tags
            }
            Spacer(minLength: 8)
            Text(MoneyFormat.transaction(txn.amountCents))
                .font(Typography.amount)
                .foregroundStyle(isIn ? Theme.accent : Theme.ink)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    /// What fits on one line: category and account with its last digits, then without them, then the category alone.
    private func subtitleVariants(_ ins: Insights, _ category: String) -> [String] {
        let account = spendingAccountWordings(ins, txn.accountID)
        guard showCategory else { return account }
        return account.map { "\(category) · \($0)" } + [category]
    }

    @ViewBuilder private var tags: some View {
        let kind = flowLabel
        if txn.pending || txn.possibleDuplicate || kind != nil {
            HStack(spacing: 5) {
                if txn.pending { StatusTag(text: "Pending") }
                if txn.possibleDuplicate { StatusTag(text: "Possible duplicate", tone: .warn) }
                if let kind { StatusTag(text: kind) }
            }
        }
    }

    private var flowLabel: String? {
        switch flow {
        case .internalTransfer: "Transfer"
        case .cardPayment: "Card payment"
        case .movedOut: "Moved out"
        case .movedIn: "Moved in"
        default: nil
        }
    }
}

/// Edit sheet: category picker, note, and "always use this category for <merchant>".
struct SpendingEditSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let txn: Transaction
    @State private var selected: CategoryID
    @State private var note: String
    @State private var always = false
    @State private var saving = false
    private let originalCategory: CategoryID

    init(txn: Transaction) {
        self.txn = txn
        originalCategory = txn.effectiveCategoryID ?? .uncategorized
        _selected = State(initialValue: originalCategory)
        _note = State(initialValue: txn.note ?? "")
    }

    private var categories: [Category] { app.ledger.categories.sorted { $0.sortOrder < $1.sortOrder } }

    /// The merchant's category came from Apple Intelligence (a model mapping).
    private var isModelMerchant: Bool {
        let key = MerchantNormalizer.normalize(txn)
        return app.ledger.merchantMap.contains { $0.normalizedMerchant == key && $0.source == .model }
    }

    /// Where the shown category came from: set by hand whenever the row has a hand-set one.
    private var source: CategorySource {
        if txn.userCategoryID != nil { return .user }
        return txn.categorySource == .merchantMap && isModelMerchant ? .model : txn.categorySource
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(txn.displayMerchant).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
                        Text("\(Fmt.money(abs(txn.amountCents))) · \(Fmt.long(txn.day)) · \(app.insights.accountName(txn.accountID))")
                            .font(Typography.sub).foregroundStyle(Theme.muted)
                        Text("\(categorySourceLabel(source)) · \(app.insights.category(txn.effectiveCategoryID ?? .uncategorized).name)")
                            .font(Typography.tiny).foregroundStyle(Theme.muted)
                        if txn.pending || txn.possibleDuplicate {
                            HStack(spacing: 5) {
                                if txn.pending { StatusTag(text: "Pending") }
                                if txn.possibleDuplicate { StatusTag(text: "Possible duplicate", tone: .warn) }
                            }
                        }
                    }
                    .listRowBackground(Theme.card)
                }
                Section("Note") {
                    TextField("Add a note", text: $note, axis: .vertical).lineLimit(1...3)
                        .listRowBackground(Theme.card)
                }
                Section {
                    Toggle(isOn: $always) {
                        Text("Always use this category for \(txn.displayMerchant)").font(Typography.body)
                    }
                    .tint(Theme.accent)
                    .listRowBackground(Theme.card)
                }
                Section("Category") {
                    ForEach(categories) { c in
                        Button { selected = c.id } label: {
                            HStack(spacing: 12) {
                                Circle().fill(c.color).frame(width: 12, height: 12)
                                Text(c.name).font(Typography.body).foregroundStyle(Theme.ink)
                                Spacer()
                                if selected == c.id {
                                    Image(systemName: "checkmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.accent)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Theme.card)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.page)
            .navigationTitle("Edit transaction")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saving = true
                        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
                        // Only a changed category (or "Always") pins one; a note-only edit leaves the category to the rules.
                        let category: CategoryID? = (selected != originalCategory || always) ? selected : nil
                        let newNote: String? = trimmed != (txn.note ?? "") ? trimmed : nil
                        Task {
                            await app.saveTransactionEdit(txn, category: category, note: newNote, always: always)
                            dismiss()
                        }
                    }
                    .disabled(saving)
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.large])
        .tint(Theme.accent)
    }
}

/// Lists transactions grouped by day; tap a row to edit.
struct SpendingGroupedRows: View {
    let rows: [(txn: Transaction, flow: FlowClass?)]
    var today: DayKey
    var showCategory = true
    var onSelect: (Transaction) -> Void

    var body: some View {
        let groups = spendingGroupByDay(rows) { $0.txn.day }
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(groups, id: \.day) { g in
                DayHeader(text: spendingDayTitle(g.day, today: today))
                ForEach(g.items, id: \.txn.id) { r in
                    Button { onSelect(r.txn) } label: {
                        SpendingTxnRow(txn: r.txn, flow: r.flow, showCategory: showCategory)
                    }
                    .buttonStyle(.plain)
                    Divider().overlay(Theme.line)
                }
            }
        }
    }
}

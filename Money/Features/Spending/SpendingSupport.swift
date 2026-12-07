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

func spendingCadenceLabel(_ c: Cadence) -> String {
    switch c {
    case .weekly: "Weekly"
    case .biweekly: "Every 2 weeks"
    case .semimonthly: "Twice a month"
    case .monthly: "Monthly"
    case .quarterly: "Quarterly"
    case .yearly: "Yearly"
    case .unknown: "Recurring"
    }
}

func spendingDayTitle(_ d: DayKey, today: DayKey) -> String {
    let rel = Fmt.relative(d, today: today)
    return rel == Fmt.short(d) ? Fmt.long(d) : "\(rel), \(Fmt.short(d))"
}

/// A small tappable filter chip that opens a menu.
struct SpendingChip<Content: View>: View {
    let label: String
    var active: Bool
    @ViewBuilder var menu: () -> Content

    var body: some View {
        Menu {
            menu()
        } label: {
            HStack(spacing: 4) {
                Text(label).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 12)
            .frame(height: 32)
            .foregroundStyle(active ? Theme.accent : Theme.ink)
            .background(active ? Theme.accentSoft : Theme.card, in: .capsule)
            .overlay(Capsule().stroke(active ? Theme.accent.opacity(0.4) : Theme.control))
        }
    }
}

/// One transaction row: category-colored initial, tags, amount. Money in is shown with a plus in accent.
struct SpendingTxnRow: View {
    @Environment(AppModel.self) private var app
    let txn: Transaction
    var flow: FlowClass? = nil
    var showCategory = true

    var body: some View {
        let ins = app.insights
        let cat = ins.category(txn.userCategoryID ?? txn.categoryID)
        let isIn = txn.amountCents < 0
        HStack(spacing: 12) {
            InitialDot(name: txn.displayMerchant, color: cat.color)
            VStack(alignment: .leading, spacing: 3) {
                Text(txn.displayMerchant)
                    .font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                Text(showCategory ? "\(cat.name) · \(ins.accountName(txn.accountID))" : ins.accountName(txn.accountID))
                    .font(Typography.tiny).foregroundStyle(Theme.muted).lineLimit(1)
                tags
            }
            Spacer(minLength: 8)
            Text(isIn ? Fmt.money(-txn.amountCents, signed: true) : Fmt.money(txn.amountCents))
                .font(Typography.amount)
                .foregroundStyle(isIn ? Theme.accent : Theme.ink)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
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

    init(txn: Transaction) {
        self.txn = txn
        _selected = State(initialValue: txn.userCategoryID ?? txn.categoryID ?? .uncategorized)
        _note = State(initialValue: txn.note ?? "")
    }

    private var categories: [Category] { app.ledger.categories.sorted { $0.sortOrder < $1.sortOrder } }

    /// The merchant's category came from Apple Intelligence (a model mapping).
    private var isModelMerchant: Bool {
        let key = MerchantNormalizer.normalize(txn)
        return app.ledger.merchantMap.contains { $0.normalizedMerchant == key && $0.source == .model }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(txn.displayMerchant).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
                        Text("\(Fmt.money(abs(txn.amountCents))) · \(Fmt.long(txn.day)) · \(app.insights.accountName(txn.accountID))")
                            .font(Typography.sub).foregroundStyle(Theme.muted)
                        Text("\(categorySourceLabel(txn.categorySource == .merchantMap && isModelMerchant ? .model : txn.categorySource)) · \(app.insights.category(txn.categoryID ?? .uncategorized).name)")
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
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saving = true
                        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task {
                            await app.setCategory(transaction: txn, to: selected, note: trimmed.isEmpty ? nil : trimmed, always: always)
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

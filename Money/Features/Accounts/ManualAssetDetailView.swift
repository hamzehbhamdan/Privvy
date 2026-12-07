import MoneyCore
import SwiftUI

/// A manual asset's dated values: what it was worth on which day. Net worth steps through them.
struct ManualAssetDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let assetID: UUID
    @State private var valueSheet: ManualValueDraft?
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false

    var body: some View {
        if let asset = app.ledger.manualAssets.first(where: { $0.id == assetID }) {
            let values = app.ledger.manualValues(asset)
            Page(title: asset.name) {
                header(asset, values)
                if values.count > 1 { chartCard(values) }
                valuesCard(values)
                settingsCard(asset)
            }
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $valueSheet) { ManualValueSheet(assetID: asset.id, draft: $0, canDelete: values.count > 1) }
            .alert("Rename asset", isPresented: $renaming) {
                TextField("Name", text: $newName)
                Button("Save") { rename(asset) }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Delete \(asset.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete asset", role: .destructive) {
                    Task {
                        await app.deleteManualAsset(asset.id)
                        dismiss()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This deletes the asset and all its values from this phone, and it stops counting in past net worth.")
            }
        } else {
            Page(title: "Asset") { Callout { Text("This asset is no longer available.") } }
        }
    }

    private func header(_ a: ManualAsset, _ values: [BalanceSnapshot]) -> some View {
        Card("Manual asset") {
            EmptyView()
        } content: {
            VStack(alignment: .leading, spacing: 4) {
                Text(Fmt.money(a.valueCents)).font(Typography.big).foregroundStyle(Theme.ink)
                Text("Current value").font(Typography.tiny).foregroundStyle(Theme.muted)
                if !a.includeInNetWorth {
                    Text("Not counted in net worth").font(Typography.tiny).foregroundStyle(Theme.muted)
                } else if let first = values.first {
                    Text("Counts in net worth from \(ManualAssetDays.long(first.day))")
                        .font(Typography.tiny).foregroundStyle(Theme.muted)
                }
            }
        }
    }

    private func chartCard(_ values: [BalanceSnapshot]) -> some View {
        // One point a day, so each value holds flat until the next one instead of curving between them.
        var points: [ChartPoint] = []
        if let first = values.first, first.day <= app.insights.today {
            var i = 0, current = first.balanceCents
            for d in DayRange(first.day, app.insights.today).days {
                while i < values.count, values[i].day <= d { current = values[i].balanceCents; i += 1 }
                points.append(ChartPoint(date: d.utcDate, value: Fmt.dollars(current)))
            }
        }
        return Card("Over time") {
            EmptyView()
        } content: {
            TrendChart(series: [.init(id: "value", points: points, color: Theme.accent, area: true, label: "Value")],
                       height: 140, fitToData: true, readoutFormat: ManualAssetDays.utc)
        }
    }

    private func valuesCard(_ values: [BalanceSnapshot]) -> some View {
        Card("Values", info: "What this asset was worth on each date. Net worth uses the latest value on or before each day, and counts nothing before the first one.") {
            Button { valueSheet = ManualValueDraft(day: nil, cents: nil) } label: {
                Image(systemName: "plus").font(.system(size: 14, weight: .semibold))
            }
            .foregroundStyle(Theme.accent)
            .accessibilityLabel("Add value")
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                VStack(spacing: 0) {
                    ForEach(values.reversed(), id: \.day) { v in
                        Button { valueSheet = ManualValueDraft(day: v.day, cents: v.balanceCents) } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(Fmt.money(v.balanceCents)).font(.system(size: 15, weight: .medium))
                                        .monospacedDigit().foregroundStyle(Theme.ink)
                                    Text("Since \(ManualAssetDays.long(v.day))").font(Typography.tiny).foregroundStyle(Theme.muted)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.faint)
                            }
                            .padding(.vertical, 8)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                Button("Add value") { valueSheet = ManualValueDraft(day: nil, cents: nil) }
                    .buttonStyle(.pillGhost)
            }
        }
    }

    private func settingsCard(_ a: ManualAsset) -> some View {
        Card("Settings") {
            EmptyView()
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Include in net worth", isOn: Binding(
                    get: { a.includeInNetWorth },
                    set: { v in Task { await app.updateManualAsset(a.id, name: a.name, includeInNetWorth: v) } }))
                    .font(Typography.body)
                    .tint(Theme.accent)
                HStack(spacing: 10) {
                    Button("Rename") {
                        newName = a.name
                        renaming = true
                    }
                    .buttonStyle(.pillGhost)
                    Spacer()
                    Button("Delete asset", role: .destructive) { confirmDelete = true }
                        .font(Typography.sub)
                        .foregroundStyle(Theme.rust)
                }
            }
        }
    }

    private func rename(_ a: ManualAsset) {
        let trimmed = newName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        Task { await app.updateManualAsset(a.id, name: trimmed, includeInNetWorth: a.includeInNetWorth) }
    }
}

enum ManualAssetDays {
    /// "Jan 10", with the year when it isn't this year.
    static func long(_ d: DayKey) -> String { Fmt.dated(d) }

    static let utc: Date.FormatStyle = {
        var f = Date.FormatStyle.dateTime.month(.abbreviated).day().year()
        f.timeZone = .gmt
        return f
    }()

    static func date(_ d: DayKey) -> Date {
        Calendar.current.date(from: DateComponents(year: d.year, month: d.month, day: d.day)) ?? Date()
    }
}

struct ManualValueDraft: Identifiable {
    let id = UUID()
    /// nil when adding a new value.
    var day: DayKey?
    var cents: Cents?
}

private struct ManualValueSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let assetID: UUID
    let draft: ManualValueDraft
    let canDelete: Bool
    @State private var value = ""
    @State private var date = Date()
    @State private var confirmDelete = false

    private var parsed: Cents? { MoneyFormat.parse(value) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Value", text: $value).keyboardType(.decimalPad)
                    DatePicker("As of", selection: $date, in: ...Date(), displayedComponents: .date)
                } footer: {
                    Text("Saving on a date that already has a value replaces it.")
                }
                if draft.day != nil && canDelete {
                    Section {
                        Button("Delete value", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .navigationTitle(draft.day == nil ? "Add value" : "Edit value")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(parsed == nil)
                }
            }
            .confirmationDialog("Delete this value?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    if let day = draft.day { Task { await app.deleteManualAssetValue(assetID, day: day) } }
                    dismiss()
                }
            }
            .onAppear {
                if let day = draft.day { date = ManualAssetDays.date(day) }
                if let c = draft.cents {
                    value = MoneyFormat.string(c, showCents: c % 100 != 0).replacingOccurrences(of: "$", with: "")
                        .replacingOccurrences(of: ",", with: "")
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func save() {
        guard let cents = parsed else { return }
        let day = DayKey.today(now: date)
        Task { await app.setManualAssetValue(assetID, day: day, cents: cents, replacing: draft.day) }
        dismiss()
    }
}

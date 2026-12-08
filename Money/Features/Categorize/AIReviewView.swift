import MoneyCore
import SwiftUI

/// What Apple Intelligence decided about merchants your bank couldn't place: unsure answers wait here for you,
/// sure ones are listed so you can correct them.
struct AIReviewView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let ins = app.insights
        let byKey = Dictionary(app.merchants.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let sorted = ins.ledger.merchantMap.filter { $0.source == .model }
            .sorted { (byKey[$0.normalizedMerchant]?.spendingCents ?? 0) > (byKey[$1.normalizedMerchant]?.spendingCents ?? 0) }
        Page(title: "Apple Intelligence") {
            statusCard
            if !app.aiReview.isEmpty {
                Card("Needs a look", warning: "\(app.aiReview.count)",
                     info: "\(app.ollama.usable ? "The model" : "Apple Intelligence") wasn't sure about these, so it didn't change them. Accept its guess or pick another category.") {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(app.aiReview, id: \.normalizedMerchant) { m in
                            reviewRow(m, merchant: byKey[m.normalizedMerchant], ins: ins)
                            Divider().overlay(Theme.line)
                        }
                    }
                }
            }
            Card("Sorted by Apple Intelligence", warning: sorted.isEmpty ? nil : "\(sorted.count)",
                 info: "Merchants Apple Intelligence placed with confidence. Change any of them; your choice is kept and the model won't change it again.") {
                if sorted.isEmpty {
                    Text("Nothing yet. Merchants your bank already categorized don't need it.")
                        .font(Typography.sub).foregroundStyle(Theme.muted)
                } else {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(sorted, id: \.normalizedMerchant) { m in
                            sortedRow(m, merchant: byKey[m.normalizedMerchant], ins: ins)
                            Divider().overlay(Theme.line)
                        }
                    }
                }
            }
        }
    }

    private var statusCard: some View {
        let remaining = app.needsModelMerchants.count
        return Card("How it works") {
            Text("When your bank leaves a merchant uncategorized or files it under a catch-all, Apple Intelligence picks a category on this \(Device.model). It sees merchant names, your bank's category label and typical amounts, never whole transactions. Your rules and your own changes always win.")
                .font(Typography.sub).foregroundStyle(Theme.muted)
            if app.ollama.usable {
                ownModelRow
            } else if let reason = AIAvailability.unavailableReason {
                Callout { Text(reason) }
            } else {
                HStack {
                    Text(remaining == 0 ? "Every merchant has a category." : "\(remaining) merchant\(remaining == 1 ? "" : "s") still to sort")
                        .font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink)
                    Spacer()
                    if remaining > 0 || app.isCategorizing {
                        Button {
                            Task { await app.categorizeRemaining() }
                        } label: {
                            HStack(spacing: 6) {
                                if app.isCategorizing { ProgressView().controlSize(.small).tint(.white) } else { Image(systemName: "sparkles") }
                                Text(app.isCategorizing ? "Sorting…" : "Sort now")
                            }
                        }
                        .buttonStyle(.pill)
                        .disabled(app.isCategorizing)
                    }
                }
            }
        }
    }

    /// With Ollama on (Mac): sort everything again with the person's own model, with how far it's got.
    private var ownModelRow: some View {
        let name = app.ollama.engine.name
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sort again with \(name)").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink)
                    Text("Your own model on this \(Device.model) looks at every merchant a model sorted, and every one still waiting. Sure answers replace the old ones; unsure ones wait here. Your rules and your own changes stay.")
                        .font(Typography.tiny).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button {
                    Task { await app.sortAgainWithOllama() }
                } label: {
                    HStack(spacing: 6) {
                        if app.isCategorizing { ProgressView().controlSize(.small).tint(.white) } else { Image(systemName: "sparkles") }
                        Text(app.isCategorizing ? "Sorting…" : "Sort Again")
                    }
                }
                .buttonStyle(.pill)
                .disabled(app.isCategorizing)
            }
            if let p = app.sortingProgress {
                ProgressView(value: Double(p.done), total: Double(max(p.total, 1))) {
                    Text(p.done == 0 ? "Loading \(name)…" : "\(p.done) of \(p.total) merchants")
                        .font(Typography.tiny).foregroundStyle(Theme.muted)
                }
                .tint(Theme.accent)
            }
        }
    }

    private func reviewRow(_ m: MerchantMapping, merchant: MerchantSummary?, ins: Insights) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(merchant?.name ?? m.normalizedMerchant).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink)
                Spacer()
                if let merchant { Text(Fmt.money(merchant.spendingCents)).font(Typography.sub).monospacedDigit().foregroundStyle(Theme.muted) }
            }
            HStack(spacing: 8) {
                Text("Guess: \(ins.category(m.categoryID).name)").font(Typography.sub).foregroundStyle(Theme.muted)
                Spacer()
                Button("Accept") { Task { await app.confirmMerchant(m.normalizedMerchant, as: m.categoryID) } }
                    .font(.system(size: 14, weight: .semibold)).tint(Theme.accent)
                categoryMenu(label: "Change", ins: ins) { await app.confirmMerchant(m.normalizedMerchant, as: $0) }
            }
        }
        .padding(.vertical, 10)
    }

    private func sortedRow(_ m: MerchantMapping, merchant: MerchantSummary?, ins: Insights) -> some View {
        let cat = ins.category(m.categoryID)
        return HStack(spacing: 12) {
            InitialDot(name: merchant?.name ?? m.normalizedMerchant, color: cat.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(merchant?.name ?? m.normalizedMerchant).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                Text("\(cat.name)\(m.confidence == .medium ? " · fairly sure" : "")").font(Typography.tiny).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 8)
            categoryMenu(label: "Change", ins: ins) { await app.confirmMerchant(m.normalizedMerchant, as: $0) }
        }
        .padding(.vertical, 9)
    }

    private func categoryMenu(label: String, ins: Insights, pick: @escaping (CategoryID) async -> Void) -> some View {
        Menu {
            ForEach(ruleCategories(ins)) { c in Button(c.name) { Task { await pick(c.id) } } }
        } label: {
            Text(label).font(.system(size: 14, weight: .medium))
        }
        .tint(Theme.accent)
        .inlineMenu()
    }
}

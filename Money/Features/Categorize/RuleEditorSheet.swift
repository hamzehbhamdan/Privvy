import MoneyCore
import SwiftUI

/// Add or edit one rule by hand, with a live preview of what it would change.
struct RuleEditorSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let existing: Rule?

    @State private var kind: RuleMatchKind
    @State private var text: String
    @State private var minText: String
    @State private var maxText: String
    @State private var pfc: String
    @State private var account: String
    @State private var category: CategoryID
    @State private var priority: Int
    @State private var priorityTouched: Bool
    @State private var confirmDelete = false
    /// What the rule would change, worked out a moment after typing pauses (it reads every transaction).
    @State private var impact: RuleImpact?

    /// What the preview depends on. The rule's own id is left out: a new rule gets a fresh one on every read.
    private struct PreviewKey: Equatable {
        var kind: RuleMatchKind
        var value: String
        var category: CategoryID
        var priority: Int
        var data: InsightsStamp
    }

    init(existing: Rule?) {
        self.existing = existing
        let r = existing
        _kind = State(initialValue: r?.matchKind ?? .merchantContains)
        let isMerchant = r?.matchKind == .merchantEquals || r?.matchKind == .merchantContains
        _text = State(initialValue: isMerchant ? r?.matchValue ?? "" : "")
        let range = r?.matchKind == .amountRange ? r.flatMap { Categorizer.parseAmountRange($0.matchValue) } : nil
        func dollars(_ c: Cents) -> String { c % 100 == 0 ? String(c / 100) : String(format: "%.2f", Double(c) / 100) }
        _minText = State(initialValue: range.map { dollars($0.lowerBound) } ?? "")
        // An empty "To" field means no upper limit (stored as $1,000,000).
        _maxText = State(initialValue: range.flatMap { $0.upperBound >= 100_000_000 ? nil : dollars($0.upperBound) } ?? "")
        _pfc = State(initialValue: r?.matchKind == .pfcDetailed ? r?.matchValue ?? "" : CategoryMap.allDetailedValues.first ?? "")
        _account = State(initialValue: r?.matchKind == .account ? r?.matchValue ?? "" : "")
        _category = State(initialValue: r?.categoryID ?? .dining)
        _priority = State(initialValue: r?.priority ?? 60)
        _priorityTouched = State(initialValue: r != nil)
    }

    private var kinds: [(RuleMatchKind, String)] {
        [(.merchantContains, "Merchant contains"), (.merchantEquals, "Merchant is exactly"), (.amountRange, "Amount between"),
         (.pfcDetailed, "Bank category is"), (.account, "Account is")]
    }

    /// The rule as currently entered, or nil if something is missing.
    private var rule: Rule? {
        let others = app.ledger.rules.filter { $0.id != existing?.id }
        let value = switch kind {
        case .merchantEquals, .merchantContains: text
        case .pfcDetailed: pfc
        case .account: account
        case .amountRange: ""
        }
        guard var r = RuleValidator.make(kind: kind, value: value, minDollars: Double(minText), maxDollars: Double(maxText),
                                         categoryID: category, categories: app.ledger.categories, existing: others) else { return nil }
        r.id = existing?.id ?? r.id
        r.priority = priority
        return r
    }

    private var previewKey: PreviewKey? {
        rule.map { PreviewKey(kind: $0.matchKind, value: $0.matchValue, category: $0.categoryID, priority: $0.priority,
                              data: app.insights.stamp) }
    }

    var body: some View {
        let ins = app.insights
        NavigationStack {
            Form {
                Section("When") {
                    Picker("Match", selection: $kind) {
                        ForEach(kinds, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    switch kind {
                    case .merchantEquals, .merchantContains:
                        TextField("Merchant, e.g. trader joe", text: $text)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    case .amountRange:
                        HStack {
                            TextField("From $", text: $minText).keyboardType(.decimalPad)
                            Text("to").foregroundStyle(Theme.muted)
                            TextField("To $ (no limit)", text: $maxText).keyboardType(.decimalPad)
                        }
                    case .pfcDetailed:
                        Picker("Bank category", selection: $pfc) {
                            ForEach(CategoryMap.allDetailedValues, id: \.self) { Text(RuleDescriber.pfcLabel($0)).tag($0) }
                        }
                        .pickerStyle(.navigationLink)
                    case .account:
                        Picker("Account", selection: $account) {
                            Text("Choose").tag("")
                            ForEach(ins.ledger.accounts.filter { !$0.isHidden }) { Text($0.displayName).tag($0.id) }
                        }
                    }
                }
                Section("Put it in") {
                    Picker("Category", selection: $category) {
                        ForEach(ruleCategories(ins)) { c in
                            Label { Text(c.name) } icon: { Circle().fill(c.color).frame(width: 10, height: 10) }.tag(c.id)
                        }
                    }
                    .pickerStyle(.navigationLink)
                }
                Section {
                    Stepper("Priority \(priority)", value: Binding(get: { priority }, set: { priority = $0; priorityTouched = true }),
                            in: 1...200)
                } footer: {
                    Text("Lower numbers win when two rules match. New rules get a number based on how specific they are.")
                }
                Section("Preview") {
                    if rule != nil {
                        if let impact {
                            Text(impactText(impact)).font(Typography.sub).foregroundStyle(Theme.muted)
                            ForEach(impact.samples) { t in
                                HStack {
                                    Text(t.displayMerchant).lineLimit(1)
                                    Spacer()
                                    Text(Fmt.dated(t.day, today: ins.today)).foregroundStyle(Theme.muted)
                                    Text(Fmt.money(abs(t.amountCents))).monospacedDigit()
                                }
                                .font(Typography.sub)
                            }
                        }
                    } else {
                        Text("Fill in the condition to see what this rule would change.")
                            .font(Typography.sub).foregroundStyle(Theme.muted)
                    }
                }
                if existing != nil {
                    Section {
                        Button("Delete rule", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .navigationTitle(existing == nil ? "New rule" : "Edit rule")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let rule else { return }
                        Task {
                            await app.saveRules([rule])
                            dismiss()
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(rule == nil)
                }
            }
            .onChange(of: kind) { updateSuggestedPriority() }
            .onChange(of: text) { updateSuggestedPriority() }
            .onAppear { updateSuggestedPriority() }
            .task(id: previewKey) {
                // Wait for a pause in typing, except the first time, so the sheet opens with its preview.
                if impact != nil { try? await Task.sleep(for: .milliseconds(250)) }
                guard !Task.isCancelled else { return }
                impact = rule.map { RulePreview.impact(of: $0, rows: ins.summary.rows, existing: ins.ledger.rules) }
            }
            .confirmationDialog("Delete this rule?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    guard let id = existing?.id else { return }
                    Task {
                        await app.deleteRule(id)
                        dismiss()
                    }
                }
            } message: {
                Text("Its transactions go back to their other categories.")
            }
        }
    }

    private func updateSuggestedPriority() {
        guard !priorityTouched else { return }
        priority = RulePriority.suggested(kind: kind, value: text)
    }
}

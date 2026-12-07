import MoneyCore
import SwiftUI

/// Category rules: describe new ones in words (Apple Intelligence), accept suggestions from your edits,
/// and edit or remove saved rules.
struct RulesView: View {
    @Environment(AppModel.self) private var app
    @State private var request = ""
    @State private var drafting = false
    @State private var drafts: [Draft] = []
    @State private var draftError: String?
    @State private var editor: RuleEditorDraft?
    @FocusState private var focused: Bool

    struct Draft: Identifiable {
        var id: UUID { rule.id }
        var rule: Rule
        var include = true
    }

    var body: some View {
        let ins = app.insights
        let suggestions = RuleSuggester.suggest(transactions: ins.ledger.transactions, rules: ins.ledger.rules)
            .filter { !app.dismissedSuggestions.contains($0.rule.matchValue) }
        Page(title: "Category rules") {
            describeCard(ins)
            if !suggestions.isEmpty { suggestionsCard(suggestions, ins) }
            rulesCard(ins)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { editor = RuleEditorDraft(rule: nil) } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add rule")
            }
        }
        .sheet(item: $editor) { RuleEditorSheet(existing: $0.rule) }
    }

    // MARK: Describe

    @ViewBuilder
    private func describeCard(_ ins: Insights) -> some View {
        Card("Describe a rule",
             info: "Write what you want in your own words. Apple Intelligence turns it into rules on this iPhone, using only your sentence, your category names and merchant names that match it.\n\nNothing is saved until you tap Save.") {
            if let reason = AIAvailability.unavailableReason {
                Callout { Text("\(reason) You can still add rules with the + button.") }
            } else {
                TextField("e.g. Uber Eats is dining, other Uber rides are transport", text: $request, axis: .vertical)
                    .lineLimit(2...4)
                    .font(Typography.body)
                    .focused($focused)
                    .padding(12)
                    .background(Theme.fill, in: .rect(cornerRadius: 12))
                    .submitLabel(.done)
                HStack {
                    Button {
                        focused = false
                        Task { await draft(ins) }
                    } label: {
                        HStack(spacing: 6) {
                            if drafting { ProgressView().controlSize(.small).tint(.white) } else { Image(systemName: "sparkles") }
                            Text(drafting ? "Drafting…" : "Draft rules")
                        }
                    }
                    .buttonStyle(.pill)
                    .disabled(drafting || request.trimmingCharacters(in: .whitespaces).count < 3)
                    Spacer()
                }
                if let draftError {
                    Text(draftError).font(Typography.sub).foregroundStyle(Theme.rust)
                }
                if !drafts.isEmpty { draftList(ins) }
            }
        }
    }

    private func draftList(_ ins: Insights) -> some View {
        let chosen = drafts.filter(\.include).map(\.rule)
        return VStack(alignment: .leading, spacing: 10) {
            ForEach($drafts) { $d in
                let replaced = AppModel.replacedRules(by: d.rule, in: ins.ledger.rules)
                let others = ins.ledger.rules.filter { r in !replaced.contains { $0.id == r.id } }
                let impact = RulePreview.impact(of: d.rule, rows: ins.summary.rows, existing: others)
                HStack(alignment: .top, spacing: 10) {
                    Button { d.include.toggle() } label: {
                        Image(systemName: d.include ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 20)).foregroundStyle(d.include ? Theme.accent : Theme.faint)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(d.include ? "Included" : "Not included")
                    VStack(alignment: .leading, spacing: 3) {
                        Text(RuleDescriber.condition(d.rule) { ins.accountName($0) })
                            .font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink)
                        Menu {
                            ForEach(ruleCategories(ins)) { c in Button(c.name) { d.rule.categoryID = c.id } }
                        } label: {
                            HStack(spacing: 4) {
                                Text("→ \(ins.category(d.rule.categoryID).name)")
                                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                            }
                            .font(.system(size: 14, weight: .medium))
                        }
                        .tint(Theme.accent)
                        Text(impactText(impact)).font(Typography.tiny)
                            .foregroundStyle(impact.matched == 0 || impact.shadowed > 0 ? Theme.amber : Theme.muted)
                        if let old = replaced.first {
                            Text("Replaces your rule for \(ins.category(old.categoryID).name)").font(Typography.tiny).foregroundStyle(Theme.amber)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            HStack(spacing: 10) {
                Button("Save \(chosen.count) rule\(chosen.count == 1 ? "" : "s")") {
                    Task {
                        await app.saveRules(chosen)
                        drafts = []
                        request = ""
                    }
                }
                .buttonStyle(.pill)
                .disabled(chosen.isEmpty)
                Button("Discard") { drafts = [] }.buttonStyle(.pillGhost)
            }
        }
        .padding(.top, 4)
    }

    private func draft(_ ins: Insights) async {
        drafting = true
        draftError = nil
        defer { drafting = false }
        switch await RuleDrafter.draft(request, insights: ins) {
        case .success(let rules):
            drafts = rules.map { Draft(rule: $0) }
        case .failure(.unavailable(let reason)):
            draftError = reason
        case .failure(.noRules):
            drafts = []
            draftError = "Couldn't turn that into a rule. Try naming a merchant and a category, like \u{201C}Costco is groceries\u{201D}."
        case .failure(.failed):
            drafts = []
            draftError = "Apple Intelligence couldn't finish that. Try a shorter sentence."
        }
    }

    // MARK: Suggestions

    private func suggestionsCard(_ list: [RuleSuggestion], _ ins: Insights) -> some View {
        Card("Suggested", info: "Merchants you've moved to the same category more than once. A rule does it for you from now on, and for past transactions too.") {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(list.prefix(5)) { s in
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Always put \(s.merchantName) in \(ins.category(s.rule.categoryID).name)?")
                            .font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink)
                        Text("You changed it \(s.count) times.").font(Typography.tiny).foregroundStyle(Theme.muted)
                        HStack(spacing: 8) {
                            Button("Add rule") { Task { await app.saveRules([s.rule]) } }.buttonStyle(.pill)
                            Button("Not now") { app.dismissSuggestion(s.rule.matchValue) }.buttonStyle(.pillGhost)
                        }
                    }
                }
            }
        }
    }

    // MARK: Saved rules

    private func rulesCard(_ ins: Insights) -> some View {
        let rules = ins.ledger.rules.sorted { ($0.priority, $0.matchValue) < ($1.priority, $1.matchValue) }
        return Card("Your rules", warning: rules.isEmpty ? nil : "\(rules.count)",
                    info: "Rules run first, before your own one-off changes, learned merchants, your bank's categories and Apple Intelligence. When two rules match, the one listed higher wins.") {
            if rules.isEmpty {
                Text("No rules yet. Turn on \u{201C}Always use this category\u{201D} when you edit a transaction, describe one above, or tap +.")
                    .font(Typography.sub).foregroundStyle(Theme.muted)
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rules) { r in
                        let impact = RulePreview.impact(of: r, rows: ins.summary.rows, existing: ins.ledger.rules)
                        Button { editor = RuleEditorDraft(rule: r) } label: {
                            HStack(spacing: 12) {
                                Circle().fill(ins.category(r.categoryID).color).frame(width: 10, height: 10)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(RuleDescriber.condition(r) { ins.accountName($0) })
                                        .font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink).lineLimit(2)
                                    Text("\(ins.category(r.categoryID).name) · \(impact.matched) transaction\(impact.matched == 1 ? "" : "s")")
                                        .font(Typography.tiny).foregroundStyle(Theme.muted)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.faint)
                            }
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Delete rule", systemImage: "trash", role: .destructive) { Task { await app.deleteRule(r.id) } }
                        }
                        Divider().overlay(Theme.line)
                    }
                }
            }
        }
    }
}

func impactText(_ i: RuleImpact) -> String {
    if i.matched == 0 { return "Matches no transactions yet" }
    var s = "Matches \(i.matched) · changes \(i.changed)"
    if i.shadowed > 0 { s += " · \(i.shadowed) kept by a stronger rule" }
    return s
}

@MainActor
func ruleCategories(_ ins: Insights) -> [Category] {
    ins.ledger.categories.filter { $0.id != .uncategorized }.sorted { $0.sortOrder < $1.sortOrder }
}

struct RuleEditorDraft: Identifiable {
    let id = UUID()
    let rule: Rule?
}

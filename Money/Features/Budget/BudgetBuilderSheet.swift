import MoneyCore
import SwiftUI

/// Builds a plan for the month from the 12-month baseline, with a live preview before saving.
struct BudgetBuilderSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let month: MonthKey

    enum IncomeSource: Hashable { case payroll, payrollSide, custom }

    @State private var source: IncomeSource = .payroll
    @State private var customText = ""
    @State private var savingsText = ""
    @State private var trim: Double = 15
    @State private var protected: Set<CategoryID> = [.fitness, .software]
    @State private var loaded = false

    private var insights: Insights { app.insights }
    /// From the background budget cache; the sheet only opens once it's there.
    private var cached: AppModel.BudgetSnapshot? { app.budgetCache[month] }
    private var inputs: BudgetInputs { cached?.inputs ?? insights.budgetInputs(month: month) }
    private var currentPlan: BudgetPlan { cached?.plan ?? insights.plan(for: month) }

    private var incomeCents: Cents {
        switch source {
        case .payroll: inputs.takeHomeCents
        case .payrollSide: inputs.totalIncomeCents
        case .custom: Self.cents(customText)
        }
    }
    private var options: BuilderOptions {
        BuilderOptions(incomeCents: incomeCents, savingsGoalCents: Self.cents(savingsText), trimPercent: trim / 100,
                       protected: protected, currentPlan: currentPlan.lines)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.gap) {
                    incomeCard
                    goalCard
                    protectedCard
                    previewCard
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.page.ignoresSafeArea())
            .navigationTitle("Plan builder")
            .inlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.fontWeight(.semibold) }
            }
        }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            let saved = currentPlan.savingsGoalCents
            if saved > 0 { savingsText = String(saved / 100) }
            if inputs.takeHomeCents == 0 { source = .custom }
        }
    }

    private var incomeCard: some View {
        Card("Income", info: "Expected take-home comes from your detected pay schedule. Choose custom to plan against a different number.") {
            SegmentedTrack(options: [(IncomeSource.payroll, "Payroll"), (.payrollSide, "With side income"), (.custom, "Custom")],
                           selection: $source)
            if source == .custom {
                dollarField("Monthly income", text: $customText)
            } else {
                HStack {
                    Text("Expected per month").font(Typography.sub).foregroundStyle(Theme.muted)
                    Spacer()
                    Text(Fmt.money(incomeCents, cents: false)).font(Typography.amount)
                }
            }
        }
    }

    private var goalCard: some View {
        Card("Savings and trim") {
            dollarField("Savings goal per month", text: $savingsText)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Trim flexible lines").font(Typography.sub).foregroundStyle(Theme.muted)
                    Spacer()
                    Text("\(Int(trim))%").font(Typography.amount)
                }
                Slider(value: $trim, in: 0...30, step: 1).tint(Theme.accent)
            }
        }
    }

    private var protectedCard: some View {
        Card("Protected lines", info: "Protected lines keep at least their average and are never scaled down to fit your income.") {
            let cats = inputs.categories.filter { $0.kind == .spending && $0.countsInBudget }
                .sorted { ($0.sortOrder, $0.id) < ($1.sortOrder, $1.id) }
            BudgetFlowChips(items: cats.map { ($0.id, $0.name, $0.color) }, selection: $protected)
        }
    }

    private var previewCard: some View {
        let b = BudgetEngine.build(inputs, options: options)
        let target = incomeCents - Self.cents(savingsText)
        let cur = currentPlan.lines
        let ids = b.lines.keys.sorted { insights.category($0).sortOrder < insights.category($1).sortOrder }
        return Card("Preview") {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Plan total").font(Typography.tiny).foregroundStyle(Theme.muted)
                    Text(Fmt.money(b.total, cents: false)).font(Typography.big)
                }
                Spacer()
                if incomeCents > 0 {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("Room under income").font(Typography.tiny).foregroundStyle(Theme.muted)
                        Text(Fmt.money(target - b.total, cents: false, signed: true))
                            .font(Typography.mid).foregroundStyle(target - b.total < 0 ? Theme.rust : Theme.accent)
                    }
                }
            }
            ForEach(Array(b.warnings.enumerated()), id: \.offset) { _, w in WarningBox(text: text(w)) }
            VStack(spacing: 0) {
                ForEach(ids, id: \.self) { id in
                    let c = insights.category(id)
                    HStack(spacing: 8) {
                        Circle().fill(c.color).frame(width: 9, height: 9)
                        Text(c.name).font(Typography.body).foregroundStyle(Theme.ink)
                        if protected.contains(id) {
                            Image(systemName: "lock.fill").font(.system(size: 10)).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        if let old = cur[id], old != b.lines[id] {
                            Text(Fmt.money(old, cents: false)).font(Typography.sub.monospacedDigit())
                                .foregroundStyle(Theme.muted).strikethrough()
                        }
                        Text(Fmt.money(b.lines[id] ?? 0, cents: false)).font(Typography.amount)
                    }
                    .padding(.vertical, 8)
                    Divider().overlay(Theme.line)
                }
            }
        }
    }

    private func text(_ w: BudgetWarning) -> String {
        switch w {
        case .exceedsIncome(let by):
            "The plan is \(Fmt.money(by, cents: false)) above your income minus the savings goal. Raise the trim or lower the goal."
        case .belowRecurring(let id, let rec):
            "\(insights.category(id).name) is below its own recurring charges (\(Fmt.money(rec, cents: false)) a month)."
        }
    }

    private func dollarField(_ title: String, text: Binding<String>) -> some View {
        HStack {
            Text(title).font(Typography.sub).foregroundStyle(Theme.muted)
            Spacer()
            HStack(spacing: 2) {
                Text("$").foregroundStyle(Theme.muted)
                TextField("0", text: text).keypad(.number).multilineTextAlignment(.trailing)
                    .font(Typography.amount).frame(width: 90)
            }
            .padding(.horizontal, 12).frame(height: 38)
            .textFieldStyle(.plain)
            .background(Theme.fill, in: .rect(cornerRadius: 10))
        }
    }

    private func save() {
        let b = BudgetEngine.build(inputs, options: options)
        var plan = currentPlan
        plan.lines = b.lines
        plan.savingsGoalCents = Self.cents(savingsText)
        plan.createdBy = .builder
        dismiss()
        Task { await app.saveBudget(plan); app.show("Budget saved") }
    }

    /// "1,250" or "1250.50" to cents; 0 for anything else, $100 million or more included (a budget's sums stay well
    /// inside what cents hold), as search reads amounts.
    static func cents(_ s: String) -> Cents {
        guard let d = Double(s.filter { $0.isNumber || $0 == "." }), d < 100_000_000 else { return 0 }
        return Cents(dollars: d) ?? 0
    }
}

/// Wrapping multi-select chips.
private struct BudgetFlowChips: View {
    let items: [(CategoryID, String, Color)]
    @Binding var selection: Set<CategoryID>

    var body: some View {
        BudgetFlowLayout(spacing: 8) {
            ForEach(items, id: \.0) { id, name, color in
                let on = selection.contains(id)
                Button {
                    if on { selection.remove(id) } else { selection.insert(id) }
                } label: {
                    HStack(spacing: 6) {
                        Circle().fill(color).frame(width: 8, height: 8)
                        Text(name).font(.system(size: 13.5, weight: .medium))
                    }
                    .padding(.horizontal, 12).frame(height: 32)
                    .foregroundStyle(on ? Theme.accent : Theme.ink)
                    .background(on ? Theme.accentSoft : Theme.fill, in: .capsule)
                    .overlay(Capsule().stroke(on ? Theme.accent : .clear, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct BudgetFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal.width ?? 300, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let r = arrange(bounds.width, subviews)
        for (i, p) in r.points.enumerated() {
            subviews[i].place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified)
        }
    }

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> (size: CGSize, points: [CGPoint]) {
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
        var pts: [CGPoint] = []
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0, x + sz.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            pts.append(CGPoint(x: x, y: y))
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
            maxX = max(maxX, x)
        }
        return (CGSize(width: maxX, height: y + rowH), pts)
    }
}

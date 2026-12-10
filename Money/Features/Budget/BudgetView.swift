import MoneyCore
import SwiftUI

struct BudgetView: View {
    @Environment(AppModel.self) private var app
    @State private var month: MonthKey?
    @State private var editing = false
    @State private var draft: [CategoryID: Cents] = [:]
    @State private var showBuilder = false
    /// Last month's (or the average's) spending to compare with. Found once per change in the data, month or choice,
    /// not on every plus or minus tap while editing.
    @State private var compareMemo = Memo<CompareKey, Cents>()

    private struct CompareKey: Equatable {
        var data: InsightsStamp
        var back: Int
        var month: MonthKey
        var day: Int
    }

    private var insights: Insights { app.insights }
    private var current: MonthKey { insights.currentMonth }
    private var shown: MonthKey { month ?? current }
    private var isCurrent: Bool { shown == current }
    private var earliest: MonthKey { current.adding(months: -12) }

    @AppStorage(Compare.storageKey) private var compareBack = 1

    /// Computed in the background by AppModel; nil until the first result for this month arrives.
    private var snapshot: AppModel.BudgetSnapshot? { app.budgetCache[shown] }
    private var updating: Bool { !app.isBudgetFresh(shown) }

    var body: some View {
        Page(title: "Budget") {
            monthSwitcher
            if !app.hasItems {
                Card("Budget") {
                    Text("Link an account to build a budget from your spending.")
                        .font(Typography.sub).foregroundStyle(Theme.muted)
                }
            } else if let snap = snapshot {
                let b = editing ? BudgetEngine.evaluate(snap.inputs, plan: draft) : snap.budget
                summaryCard(b, snap).slot(.side)
                advisorSlot.slot(.side)
                linesCard(b, snap).slot(.main)
            } else {
                Card(isCurrent ? "This month" : "That month") { LoadingRow(text: "Loading budget") }
            }
        }
        .askButton()
        .toolbar {
            ToolbarItem(placement: .barTrailing) {
                if isCurrent && app.hasItems && snapshot != nil {
                    if editing {
                        Button("Save") { save() }.fontWeight(.semibold)
                    } else {
                        Menu {
                            Button("Edit lines", systemImage: "slider.horizontal.3") { startEditing() }
                            Button("Plan builder", systemImage: "wand.and.stars") { showBuilder = true }
                        } label: { Text("Edit") }
                    }
                }
            }
            ToolbarItem(placement: .barLeading) {
                if editing { Button("Cancel") { editing = false; draft = [:] } }
            }
        }
        .sheet(isPresented: $showBuilder) {
            BudgetBuilderSheet(month: shown).macSheet(width: 640, height: 720)
        }
        .task(id: shown) {
            app.loadBudget(shown)
            // Warm the month the arrows lead to next, so stepping back is instant.
            if shown > earliest { app.loadBudget(shown.previous) }
        }
        .task {
            #if DEBUG
            guard (try? await Task.sleep(for: .seconds(8))) != nil else { return }
            if ProcessInfo.processInfo.arguments.contains("-budgetBuilder") { showBuilder = true }
            if ProcessInfo.processInfo.arguments.contains("-budgetEdit") { startEditing() }
            #endif
        }
    }

    // MARK: Advisor

    /// The advisor's notes card (v1.2, spec 8.3). Hidden when the on-device model is unavailable, and while editing.
    @ViewBuilder private var advisorSlot: some View {
        if !editing { BudgetAdvisorCard(month: shown) }
    }

    // MARK: Month switcher

    @ViewBuilder private var monthSwitcher: some View {
        #if os(macOS)
        // The Mac reads like Calendar: the month on the left, arrows and a way back to today on the right.
        HStack(spacing: 10) {
            Text(Fmt.month(shown)).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
            if !isCurrent { StatusTag(text: "Read only", tone: .neutral) }
            Spacer()
            if !isCurrent {
                Button("This Month") { month = nil }.disabled(editing)
            }
            ControlGroup {
                Button { step(-1) } label: { Image(systemName: "chevron.left") }
                    .disabled(shown <= earliest || editing)
                    .help("Previous month")
                    .accessibilityLabel("Previous month")
                Button { step(1) } label: { Image(systemName: "chevron.right") }
                    .disabled(shown >= current || editing)
                    .help("Next month")
                    .accessibilityLabel("Next month")
            }
            .fixedSize()
        }
        .padding(.horizontal, 2)
        #else
        iPhoneMonthSwitcher
        #endif
    }

    private var iPhoneMonthSwitcher: some View {
        HStack {
            Button { step(-1) } label: { Image(systemName: "chevron.left").frame(width: 36, height: 36) }
                .disabled(shown <= earliest || editing)
                .accessibilityLabel("Previous month")
            Spacer()
            VStack(spacing: 2) {
                Text(Fmt.month(shown)).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.ink)
                if !isCurrent { Text("Read only").font(Typography.tiny).foregroundStyle(Theme.muted) }
            }
            Spacer()
            Button { step(1) } label: { Image(systemName: "chevron.right").frame(width: 36, height: 36) }
                .disabled(shown >= current || editing)
                .accessibilityLabel("Next month")
        }
        .foregroundStyle(Theme.accent)
        .padding(.horizontal, 6)
        .padding(.top, 4)
    }

    private func step(_ n: Int) {
        let next = shown.adding(months: n)
        guard next <= current, next >= earliest else { return }
        month = next
    }

    // MARK: Summary

    private func summaryCard(_ b: BudgetMonth, _ snap: AppModel.BudgetSnapshot) -> some View {
        let s = b.summary
        let over = s.freeToSpendCents < 0
        return Card(isCurrent ? "This month" : "That month",
                    info: "Free to spend is the plan minus what you have spent and the recurring bills still due this month.\n\nSafe per day spreads that over the days left, including today.\n\nThe projection adds your usual daily pace for the rest of the month.\n\nThe comparison uses the same days of the month you pick.",
                    trailing: {
                        HStack(spacing: 8) {
                            if updating { ProgressView().controlSize(.mini).accessibilityLabel("Updating") }
                            StatusTag(text: budgetLabel(s.status), tone: budgetTone(s.status))
                        }
                    }) {
            VStack(alignment: .leading, spacing: 4) {
                Text(over ? "Over by" : "Free to spend").font(Typography.sub).foregroundStyle(Theme.muted)
                Text(Fmt.money(abs(s.freeToSpendCents), cents: false))
                    .font(Typography.big).foregroundStyle(over ? Theme.rust : Theme.ink)
            }
            ProgressBar(fraction: frac(s.spentCents, s.planTotalCents),
                        committed: frac(s.billsDueCents, s.planTotalCents),
                        color: over ? Theme.rust : Theme.accent, height: 10)
            HStack(alignment: .top) {
                stat("Spent", Fmt.money(s.spentCents, cents: false))
                Spacer()
                stat("Bills still due", Fmt.money(s.billsDueCents, cents: false))
                Spacer()
                stat("Plan", Fmt.money(s.planTotalCents, cents: false))
            }
            compareRow(spent: s.spentCents)
            Divider().overlay(Theme.line)
            HStack(alignment: .top) {
                if isCurrent {
                    stat("Safe per day", Fmt.money(s.safePerDayCents, cents: false))
                    Spacer()
                    stat("Days left", "\(budgetDaysLeftToday(s))")
                    Spacer()
                }
                stat(isCurrent ? "Projected" : "Total", Fmt.money(s.projectedTotalCents, cents: false),
                     sub: "of \(Fmt.money(s.planTotalCents, cents: false)) plan")
            }
        }
    }

    /// Spent so far against the same days of an earlier month (or the 12-month average), picked from a menu.
    private func compareRow(spent: Cents) -> some View {
        let day = isCurrent ? insights.today.day : shown.daysInMonth
        let key = CompareKey(data: app.stamp, back: compareBack, month: shown, day: day)
        let other = compareMemo.get(key) { Compare.spent(insights.summary, back: compareBack, from: shown, throughDay: day) }
        let diff = spent - other
        return HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(isCurrent ? "By this day" : "Whole month").font(Typography.tiny).foregroundStyle(Theme.muted)
                if other > 0 {
                    Text("\(Fmt.money(abs(diff), cents: false)) \(diff > 0 ? "more" : diff < 0 ? "less" : "the same")")
                        .font(Typography.mid).foregroundStyle(diff > 0 ? Theme.rust : Theme.accent)
                    Text("\(Fmt.money(other, cents: false)) spent then").font(Typography.tiny).foregroundStyle(Theme.muted)
                } else {
                    Text("No spending to compare").font(Typography.sub).foregroundStyle(Theme.muted)
                }
            }
            Spacer()
            CompareMenu(back: $compareBack, month: shown)
        }
    }

    private func stat(_ title: String, _ value: String, sub: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(Typography.tiny).foregroundStyle(Theme.muted)
            Text(value).font(Typography.mid).foregroundStyle(Theme.ink)
            if let sub { Text(sub).font(Typography.tiny).foregroundStyle(Theme.muted) }
        }
    }

    // MARK: Lines

    private func linesCard(_ b: BudgetMonth, _ snap: AppModel.BudgetSnapshot) -> some View {
        Card("Categories", warning: editing ? "editing" : nil,
             info: "Each bar shows what you have spent. The lighter part is recurring bills still due.\n\nThe tag compares your projected month to the target: on track, close (within 10%), or over pace.") {
            VStack(spacing: 0) {
                ForEach(Array(b.lines.enumerated()), id: \.element.category) { i, line in
                    if i > 0 { Divider().overlay(Theme.line) }
                    BudgetLineRow(line: line, category: insights.category(line.category), note: note(for: line, snap),
                                  editing: editing) { delta in
                        let base = draft[line.category] ?? line.targetCents
                        draft[line.category] = max(0, base + delta)
                    }
                }
            }
        }
    }

    private func note(for line: BudgetLine, _ snap: AppModel.BudgetSnapshot) -> String {
        let plan = snap.plan, inputs = snap.inputs
        if let saved = plan.notes[line.category], !saved.isEmpty { return saved }
        let id = line.category
        let base = inputs.baseline[id] ?? 0
        let recurring = inputs.recurringMonthly[id] ?? 0
        let cat = insights.category(id)
        let avg = "Your 12-month average is \(Fmt.money(base, cents: false))."
        if BudgetEngine.isFixed(cat, inputs: inputs) {
            return "\(avg) This is a fixed line, so the target keeps the average, rounded up to the next $25."
        }
        let by = plan.createdBy == .user ? " You set this target." : ""
        if line.targetCents >= base && base > 0 {
            return "\(avg) This line is protected, so it was not trimmed.\(by)"
        }
        if base > 0 {
            let cut = Double(base - line.targetCents) / Double(base)
            var t = "\(avg) The target is \(Fmt.percent(max(0, cut))) below that after the trim.\(by)"
            if recurring > 0 { t += " Recurring charges here come to \(Fmt.money(recurring, cents: false)) a month." }
            return t
        }
        return "There is little history for this category, so the target is a starting point.\(by)"
    }

    // MARK: Edit

    private func startEditing() {
        guard let snap = snapshot else { return }
        var d = snap.plan.lines
        for l in snap.budget.lines where d[l.category] == nil { d[l.category] = l.targetCents }
        draft = d
        editing = true
    }

    private func save() {
        guard var p = snapshot?.plan else { return }
        p.lines = draft
        p.createdBy = .user
        editing = false
        draft = [:]
        Task { await app.saveBudget(p); app.show("Budget saved") }
    }

    private func frac(_ a: Cents, _ b: Cents) -> Double { b > 0 ? Double(a) / Double(b) : 0 }
}

/// Days left in the current month counting today. `BudgetSummary.daysLeft` counts only the days after today (it is 0
/// on the last day), but Safe per day divides by the days after today plus today. Showing this number keeps
/// "Safe per day × days left ≈ Free to spend" true on screen. For the current month only.
func budgetDaysLeftToday(_ s: BudgetSummary) -> Int { s.daysLeftShown(isCurrentMonth: true) }

/// "12 days left", "1 day left".
func budgetDaysLeftText(_ s: BudgetSummary) -> String {
    let n = budgetDaysLeftToday(s)
    return "\(n) \(n == 1 ? "day" : "days") left"
}

func budgetLabel(_ s: BudgetStatus) -> String {
    switch s { case .onTrack: "On track"; case .close: "Close"; case .overPace: "Over pace" }
}

func budgetTone(_ s: BudgetStatus) -> StatusTag.Tone {
    switch s { case .onTrack: .good; case .close: .warn; case .overPace: .bad }
}

private struct BudgetLineRow: View {
    let line: BudgetLine
    let category: Category
    let note: String
    let editing: Bool
    let adjust: (Cents) -> Void
    @State private var showNote = false

    var body: some View {
        let over = line.spentCents > line.targetCents
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle().fill(category.color).frame(width: 10, height: 10)
                Text(category.name).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink)
                Button { withAnimation(.snappy) { showNote.toggle() } } label: {
                    Text("?").font(.system(size: 11, weight: .semibold))
                        .frame(width: 18, height: 18)
                        .foregroundStyle(showNote ? Theme.accent : Theme.muted)
                        .overlay(Circle().stroke(showNote ? Theme.accent : Theme.control, lineWidth: 1.5))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("How this target was set")
                Spacer(minLength: 4)
                if !editing { StatusTag(text: budgetLabel(line.status), tone: budgetTone(line.status)) }
            }
            if showNote {
                Text(note).font(Typography.sub).foregroundStyle(Theme.muted)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.fill, in: .rect(cornerRadius: 12))
            }
            ProgressBar(fraction: line.targetCents > 0 ? Double(line.spentCents) / Double(line.targetCents) : (line.spentCents > 0 ? 1 : 0),
                        committed: line.targetCents > 0 ? Double(line.upcomingCents) / Double(line.targetCents) : 0,
                        color: over ? Theme.rust : category.color)
            HStack {
                Text("\(Fmt.money(line.spentCents, cents: false)) spent")
                    .foregroundStyle(over ? Theme.rust : Theme.ink)
                if line.upcomingCents > 0 {
                    Text("+ \(Fmt.money(line.upcomingCents, cents: false)) due").foregroundStyle(Theme.muted)
                }
                Spacer()
                if editing {
                    HStack(spacing: 10) {
                        stepButton("minus", -BudgetEngine.step)
                        Text(Fmt.money(line.targetCents, cents: false)).font(Typography.amount).frame(minWidth: 62)
                        stepButton("plus", BudgetEngine.step)
                    }
                } else {
                    Text("of \(Fmt.money(line.targetCents, cents: false))").foregroundStyle(Theme.muted)
                }
            }
            .font(Typography.sub.monospacedDigit())
        }
        .padding(.vertical, 12)
    }

    private func stepButton(_ icon: String, _ delta: Cents) -> some View {
        Button { adjust(delta) } label: {
            Image(systemName: icon).font(.system(size: 13, weight: .semibold))
                .frame(width: 32, height: 32)
                .foregroundStyle(Theme.accent)
                .background(Theme.accentSoft, in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(delta > 0 ? "Add $25" : "Remove $25")
    }
}

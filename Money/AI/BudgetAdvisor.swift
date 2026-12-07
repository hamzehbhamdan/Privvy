import Foundation
import FoundationModels
import MoneyCore
import SwiftUI

@Generable
struct BudgetAdvice {
    @Guide(description: "Short observations about specific categories, one per item, at most 140 characters each. Only use numbers from the input.", .maximumCount(5))
    var notes: [String]
    @Guide(description: "Exactly two sentences summarizing the month. Only use numbers from the input.")
    var summary: String
}

/// Budget advisor (spec 8.3). All numbers are precomputed; the model only words them.
enum BudgetAdvisor {
    struct Row: Sendable, Equatable {
        var name: String
        var baseline: Cents
        var lastMonth: Cents
        var thisMonth: Cents
        var target: Cents
        var recurring: Cents
    }

    struct Input: Sendable, Equatable {
        var monthLabel: String
        var rows: [Row]
        var income: Cents
        var savingsGoal: Cents

        /// Every dollar amount the model is allowed to quote.
        var allowedDollars: [Double] {
            var cents: [Cents] = [income, savingsGoal]
            for r in rows { cents += [r.baseline, r.lastMonth, r.thisMonth, r.target, r.recurring] }
            return cents.map { Double($0) / 100 }
        }

        var promptText: String {
            func d(_ c: Cents) -> String { "$" + String(Int((Double(c) / 100).rounded())) }
            var lines = rows.map {
                "\($0.name): baseline \(d($0.baseline)), last month \(d($0.lastMonth)), this month so far \(d($0.thisMonth)), target \(d($0.target)), recurring \(d($0.recurring))"
            }
            lines.append("Monthly income \(d(income)); savings goal \(d(savingsGoal)).")
            return "Month: \(monthLabel)\n" + lines.joined(separator: "\n")
        }
    }

    struct Result: Sendable, Equatable {
        var notes: [String]
        var summary: String
    }

    // MARK: Input from the app's numbers

    static func makeInput(insights: Insights, month: MonthKey) -> Input {
        let budget = insights.budget(month: month)
        let inputs = insights.budgetInputs(month: month)
        let baseline = insights.baseline(before: month)
        let prev = month.previous
        let last = insights.summary.spendingByCategory(range: DayRange(prev.firstDay, prev.lastDay), budgetOnly: true)
        let recurring = insights.recurringMonthlyByCategory()
        let rows = budget.lines.filter { $0.targetCents > 0 }.map { l in
            Row(name: insights.category(l.category).name, baseline: baseline[l.category] ?? 0, lastMonth: last[l.category] ?? 0,
                thisMonth: l.spentCents, target: l.targetCents, recurring: recurring[l.category] ?? 0)
        }
        return Input(monthLabel: Fmt.month(month), rows: rows, income: inputs.takeHomeCents + inputs.sideIncomeCents,
                     savingsGoal: insights.plan(for: month).savingsGoalCents)
    }

    // MARK: Validation (pure)

    /// Dollar values mentioned in the text. Handles "$1,234", "1234", "1234.50" and "1.2k". The flag marks "k" forms,
    /// which are approximate.
    static func numbers(in text: String) -> [(value: Double, approximate: Bool)] {
        guard let re = try? NSRegularExpression(pattern: #"\d[\d,]*(?:\.\d+)?(?:[kK](?![A-Za-z]))?"#) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            var s = ns.substring(with: m.range).replacingOccurrences(of: ",", with: "")
            let isK = s.lowercased().hasSuffix("k")
            if isK { s.removeLast() }
            guard let v = Double(s) else { return nil }
            return isK ? (v * 1000, true) : (v, false)
        }
    }

    /// True when every number in `text` appears in `allowed` (dollars). Whole-dollar rounding is accepted for exact
    /// forms; "k" forms may differ by up to $50.
    static func numbersAreGrounded(_ text: String, allowed: [Double]) -> Bool {
        numbers(in: text).allSatisfy { n in
            allowed.contains { a in
                n.approximate ? abs(a - n.value) <= 50 : (abs(a - n.value) < 0.51 || abs(a.rounded() - n.value) < 0.01)
            }
        }
    }

    /// Drops notes over 140 characters or quoting a number that is not in the input. Returns nil when the summary fails.
    static func validate(_ advice: (notes: [String], summary: String), input: Input) -> Result {
        let allowed = input.allowedDollars
        let notes = advice.notes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.count <= 140 && numbersAreGrounded($0, allowed: allowed) }
        let summary = numbersAreGrounded(advice.summary, allowed: allowed) ? advice.summary : ""
        return Result(notes: notes, summary: summary)
    }

    // MARK: Model call

    static func advise(input: Input) async -> Result? {
        guard AIAvailability.isAvailable, !input.rows.isEmpty else { return nil }
        let session = LanguageModelSession(instructions: """
            You review a monthly budget. Write plain, calm observations about specific categories, \
            one category per note, each note a single sentence. \
            Quote only dollar amounts that appear in the input, never compute new numbers, and never use percentages.
            """)
        do {
            let r = try await session.respond(to: input.promptText, generating: BudgetAdvice.self,
                                              options: GenerationOptions(temperature: 0.3))
            return validate((r.content.notes, r.content.summary), input: input)
        } catch {
            return nil
        }
    }
}

#if DEBUG
extension BudgetAdvisor {
    /// Cheap checks for the pure validator; call from a debugger or a test target.
    static func selfTest() -> Bool {
        let input = Input(monthLabel: "Dec", rows: [Row(name: "Dining", baseline: 40_000, lastMonth: 123_400, thisMonth: 12_000,
                                                        target: 38_000, recurring: 0)], income: 500_000, savingsGoal: 100_000)
        let ok = ["Dining ran $1,234 last month.", "Dining ran 1234 last month.", "Dining ran 1.2k last month.", "Target is $380."]
        let bad = ["Dining ran $1,500 last month.", "Dining is up 20% on baseline.", "Dining ran $1,234 over 3 weeks."]
        let a = input.allowedDollars
        return ok.allSatisfy { numbersAreGrounded($0, allowed: a) } && bad.allSatisfy { !numbersAreGrounded($0, allowed: a) }
    }
}
#endif

/// Card for the Budget screen: "Get suggestions" button, notes and a summary. Hidden when AI is unavailable.
struct BudgetAdvisorCard: View {
    let month: MonthKey
    @Environment(AppModel.self) private var app
    @State private var result: BudgetAdvisor.Result?
    @State private var loading = false
    @State private var failed = false

    var body: some View {
        if AIAvailability.isAvailable {
            Card("Suggestions", info: "Written on this device from your budget numbers. Nothing leaves your phone, and every dollar amount comes from your data.") {
                VStack(alignment: .leading, spacing: 12) {
                    if let result {
                        if !result.summary.isEmpty {
                            Callout(accent: true) { Text(result.summary) }
                        }
                        ForEach(result.notes, id: \.self) { note in
                            HStack(alignment: .top, spacing: 8) {
                                Circle().fill(Theme.accent).frame(width: 6, height: 6).padding(.top, 7)
                                Text(note).font(Typography.body).foregroundStyle(Theme.ink)
                            }
                        }
                        if result.notes.isEmpty && result.summary.isEmpty {
                            Text("Nothing to suggest this time.").font(Typography.sub).foregroundStyle(Theme.muted)
                        }
                    } else if failed {
                        Text("Couldn't write suggestions just now. Try again in a moment.")
                            .font(Typography.sub).foregroundStyle(Theme.muted)
                    }
                    Button {
                        Task { await run() }
                    } label: {
                        HStack(spacing: 8) {
                            if loading { ProgressView().controlSize(.small) }
                            Text(result == nil ? "Get suggestions" : "Refresh suggestions")
                        }
                    }
                    .buttonStyle(.pillGhost)
                    .disabled(loading)
                }
            }
        }
    }

    private func run() async {
        loading = true
        failed = false
        let input = BudgetAdvisor.makeInput(insights: app.insights, month: month)
        let r = await BudgetAdvisor.advise(input: input)
        if let r { result = r } else { failed = true }
        loading = false
    }
}

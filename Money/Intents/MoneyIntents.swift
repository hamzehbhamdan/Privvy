import AppIntents
import MoneyCore

// Siri and Shortcuts. Every answer comes from the same model and calculators as the screens, so Siri and the app
// never disagree. Each intent needs the iPhone unlocked, because Siri reads amounts out loud.

// MARK: - Shared

enum MoneyIntentError: Error, CustomLocalizedStringResourceConvertible {
    case notReady, noAccounts

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notReady: "Money couldn't open your data. Open the app and try again."
        case .noAccounts: "There's nothing to look at yet. Link an account or import a statement in Money first."
        }
    }
}

@MainActor
enum IntentAnswers {
    /// The app's numbers, loading the store first when Siri started the app.
    static func insights(_ app: AppModel) async throws -> Insights {
        await app.load()
        guard app.phase == .ready else { throw MoneyIntentError.notReady }
        guard !app.ledger.accounts.isEmpty else { throw MoneyIntentError.noAccounts }
        return app.insights
    }

    /// Answer text for speech: bullet lines become one sentence ("Rent $1,850 on Dec 10; Netflix $15.49 on Dec 12").
    static func spoken(_ text: String) -> String {
        var lead: [String] = [], items: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if let marker = ["- ", "• ", "* "].first(where: { line.hasPrefix($0) }) {
                items.append(String(line.dropFirst(marker.count)))
            } else {
                lead.append(line)
            }
        }
        var out = lead.joined(separator: " ")
        if !items.isEmpty {
            if out.hasSuffix(":") || out.isEmpty { out += (out.isEmpty ? "" : " ") + items.joined(separator: "; ") + "." }
            else { out += " " + items.joined(separator: "; ") + "." }
        }
        return out.replacingOccurrences(of: "**", with: "")
    }
}

// MARK: - Spending

enum SpendPeriod: String, AppEnum {
    case today, thisWeek, thisMonth, lastMonth, thisYear

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Period"
    static let caseDisplayRepresentations: [SpendPeriod: DisplayRepresentation] = [
        .today: DisplayRepresentation(title: "Today", synonyms: ["today"]),
        .thisWeek: DisplayRepresentation(title: "This Week", synonyms: ["this week", "the past week", "the last 7 days"]),
        .thisMonth: DisplayRepresentation(title: "This Month", synonyms: ["this month"]),
        .lastMonth: DisplayRepresentation(title: "Last Month", synonyms: ["last month"]),
        .thisYear: DisplayRepresentation(title: "This Year", synonyms: ["this year"]),
    ]

    /// "This week" is the last 7 days, like the Home card.
    func range(today: DayKey) -> DayRange {
        switch self {
        case .today: DayRange(today, today)
        case .thisWeek: DayRange(today.adding(days: -6), today)
        case .thisMonth: DayRange(today.monthKey.firstDay, today)
        case .lastMonth: DayRange(today.monthKey.adding(months: -1).firstDay, today.monthKey.adding(months: -1).lastDay)
        case .thisYear: DayRange(DayKey(today.year, 1, 1), today)
        }
    }

    var phrase: String {
        switch self {
        case .today: "today"
        case .thisWeek: "in the last 7 days"
        case .thisMonth: "this month"
        case .lastMonth: "last month"
        case .thisYear: "this year"
        }
    }
}

struct SpendingCategoryEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Category"
    static let defaultQuery = SpendingCategoryQuery()
    var id: String
    var name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct SpendingCategoryQuery: EntityStringQuery {
    @Dependency private var app: AppModel

    @MainActor func entities(for identifiers: [String]) async throws -> [SpendingCategoryEntity] {
        await all().filter { identifiers.contains($0.id) }
    }

    @MainActor func entities(matching string: String) async throws -> [SpendingCategoryEntity] {
        let q = string.lowercased()
        return await all().filter { $0.name.lowercased().contains(q) || q.contains($0.name.lowercased()) }
    }

    @MainActor func suggestedEntities() async throws -> [SpendingCategoryEntity] { await all() }

    @MainActor private func all() async -> [SpendingCategoryEntity] {
        await app.load()
        return app.ledger.categories.filter { $0.kind == .spending }.sorted { $0.sortOrder < $1.sortOrder }
            .map { SpendingCategoryEntity(id: $0.id.rawValue, name: $0.name) }
    }
}

struct SpendingIntent: AppIntent {
    static let title: LocalizedStringResource = "Spending"
    static let description = IntentDescription("How much you've spent, in total or in one category.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Period", default: .thisMonth) var period: SpendPeriod
    @Parameter(title: "Category") var category: SpendingCategoryEntity?
    @Dependency private var app: AppModel

    static var parameterSummary: some ParameterSummary {
        Summary("Spending \(\.$period)") { \.$category }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Double> & ProvidesDialog {
        let ins = try await IntentAnswers.insights(app)
        let range = period.range(today: ins.today)
        let cents = category.map { ins.summary.spendingByCategory(range: range)[CategoryID($0.id)] ?? 0 }
            ?? ins.summary.totalSpending(range: range)
        let text = "You've spent \(Fmt.money(cents))\(category.map { " on \($0.name)" } ?? "") \(period.phrase)."
        return .result(value: Double(cents) / 100, dialog: "\(text)")
    }
}

// MARK: - Net worth

struct NetWorthIntent: AppIntent {
    static let title: LocalizedStringResource = "Net Worth"
    static let description = IntentDescription("Your net worth today and how it changed over the past month.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Dependency private var app: AppModel

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Double> & ProvidesDialog {
        let ins = try await IntentAnswers.insights(app)
        let nw = ins.netWorthCents
        var text = "Your net worth is \(Fmt.money(nw, cents: false))."
        if let c = NetWorthSeries.change(ins.netWorthDays, over: .oneMonth, today: ins.today), c.deltaCents != 0 {
            let amount = Fmt.money(abs(c.deltaCents), cents: false)
            let dir = c.deltaCents > 0 ? "up" : "down"
            text += c.cashOnly ? " Your cash and debts are \(dir) \(amount) over the past month."
                               : " That's \(dir) \(amount) over the past month."
        }
        return .result(value: Double(nw) / 100, dialog: "\(text)")
    }
}

// MARK: - Bills

struct UpcomingBillsIntent: AppIntent {
    static let title: LocalizedStringResource = "Upcoming Bills"
    static let description = IntentDescription("Bills and card payments due soon.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Days ahead", default: 7, inclusiveRange: (1, 60)) var days: Int
    @Dependency private var app: AppModel

    static var parameterSummary: some ParameterSummary { Summary("Bills due in the next \(\.$days) days") }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let ins = try await IntentAnswers.insights(app)
        let due = ins.upcoming(days: days).filter { $0.kind != .income }
        let span = days == 1 ? "today" : "in the next \(days) days"
        let text: String
        if due.isEmpty {
            text = "Nothing is due \(span)."
        } else {
            let total = due.reduce(Cents(0)) { $0 + $1.cents }
            var names = due.prefix(3).map { "\($0.title) \(Fmt.money($0.cents)) on \(Fmt.short($0.day))" }
            if due.count > 3 { names.append("\(due.count - 3) more") }
            let list = names.count > 1 ? names.dropLast().joined(separator: ", ") + " and " + names.last! : names[0]
            text = "\(due.count) \(due.count == 1 ? "payment is" : "payments are") due \(span), \(Fmt.money(total)) in all: \(list)."
        }
        return .result(value: text, dialog: "\(text)")
    }
}

// MARK: - Budget

struct BudgetStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Budget Status"
    static let description = IntentDescription("What you've spent this month against your plan.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Dependency private var app: AppModel

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let ins = try await IntentAnswers.insights(app)
        let text = AskData(insights: ins).budgetStatus(month: ins.currentMonth.string).sentence
        return .result(value: text, dialog: "\(text)")
    }
}

// MARK: - Ask

struct AskMoneyIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Money"
    static let description = IntentDescription("Ask a question about your spending, budget, bills, balances or net worth.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Question", requestValueDialog: "What would you like to know?") var question: String
    @Dependency private var app: AppModel

    static var parameterSummary: some ParameterSummary { Summary("Ask Money \(\.$question)") }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let ins = try await IntentAnswers.insights(app)
        let model = AskModel()
        await model.ask(question, insights: ins)
        let answer = IntentAnswers.spoken(model.messages.last?.answer ?? "")
        let text = answer.isEmpty ? "I couldn't answer that. Try asking in a different way." : answer
        return .result(value: text, dialog: "\(text)")
    }
}

// MARK: - Phrases

struct MoneyShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SpendingIntent(), phrases: [
            "How much did I spend in \(.applicationName)",
            "How much have I spent \(\.$period) in \(.applicationName)",
            "\(.applicationName) spending",
            "\(.applicationName) spending \(\.$period)",
        ], shortTitle: "Spending", systemImageName: "creditcard")
        AppShortcut(intent: NetWorthIntent(), phrases: [
            "What's my net worth in \(.applicationName)",
            "\(.applicationName) net worth",
        ], shortTitle: "Net Worth", systemImageName: "chart.line.uptrend.xyaxis")
        AppShortcut(intent: UpcomingBillsIntent(), phrases: [
            "What's due in \(.applicationName)",
            "What bills are coming up in \(.applicationName)",
            "\(.applicationName) bills",
        ], shortTitle: "Upcoming Bills", systemImageName: "calendar")
        AppShortcut(intent: BudgetStatusIntent(), phrases: [
            "Am I on budget in \(.applicationName)",
            "How's my budget in \(.applicationName)",
            "\(.applicationName) budget",
        ], shortTitle: "Budget", systemImageName: "chart.bar")
        AppShortcut(intent: AskMoneyIntent(), phrases: [
            "Ask \(.applicationName)",
            "Ask \(.applicationName) a question",
        ], shortTitle: "Ask Money", systemImageName: "sparkles")
    }
}

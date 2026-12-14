import Foundation

/// What a question is about, for the Topics screen.
public enum QuestionTopic: String, CaseIterable, Sendable {
    case spending, income, accounts, netWorth, budget, bills, planning

    public var title: String {
        switch self {
        case .spending: return "Spending"
        case .income: return "Income"
        case .accounts: return "Accounts"
        case .netWorth: return "Net worth"
        case .budget: return "Budget"
        case .bills: return "Bills"
        case .planning: return "Planning"
        }
    }
}

/// The Ask's questions: the only kinds it answers. Each is one thing code works out exactly from the person's data.
/// A question that isn't one of these, or whose details can't be read, gets "I can't answer that yet" and suggestions.
public struct QuestionKind: Sendable, Hashable, Identifiable {
    public enum Slot: String, Sendable {
        /// A period: a month, this or last month, this year, the last N months. Defaults per kind when none is named.
        case period
        /// One category or store.
        case thing
        /// Two categories or stores.
        case things2
        /// One account or kind of account (checking, savings, cards, investments, checking and savings, a named one).
        case account
        /// Two accounts or kinds of account.
        case accounts2
        /// One recurring bill or subscription.
        case stream
        /// Two recurring bills or subscriptions.
        case streams2
        /// A dollar amount.
        case amount
        /// Two months (or one, against the month before).
        case monthPair
        /// A net worth span: a week, a month, 3 months, 6 months, a year, all time.
        case span
        /// Days ahead, or up to the end of the month or year.
        case window
        /// One month, this one by default.
        case month
    }

    public let id: String
    public let topic: QuestionTopic
    /// What the person sees as a suggestion.
    public let suggestion: String
    /// What Apple reads when it picks the kind.
    public let about: String
    public let slots: [Slot]
    /// Slots the kind can do without (a default, or all spending).
    public var optional: [Slot]

    public init(id: String, topic: QuestionTopic, suggestion: String, about: String, slots: [Slot], optional: [Slot] = []) {
        self.id = id
        self.topic = topic
        self.suggestion = suggestion
        self.about = about
        self.slots = slots
        self.optional = optional
    }

    public static func named(_ id: String) -> QuestionKind? { all.first { $0.id == id } }
}

extension QuestionKind {
    public static let all: [QuestionKind] = [
        // Spending
        .init(id: "spendTotal", topic: .spending, suggestion: "How much did I spend last month?",
              about: "Total spending in a period, all categories together.", slots: [.period], optional: [.period]),
        .init(id: "spendOn", topic: .spending, suggestion: "How much did I spend on groceries this month?",
              about: "Spending on one category or at one store in a period.", slots: [.thing, .period], optional: [.period]),
        .init(id: "spendCompare", topic: .spending, suggestion: "Did I spend more on dining or shopping in November?",
              about: "Spending on two categories or stores in the same period, side by side.", slots: [.things2, .period], optional: [.period]),
        .init(id: "spendByCategory", topic: .spending, suggestion: "Where did my money go last month?",
              about: "Spending split by category, or the biggest category, in a period.", slots: [.period], optional: [.period]),
        .init(id: "topStores", topic: .spending, suggestion: "Where do I spend the most?",
              about: "The stores or places with the most spending in a period.", slots: [.period], optional: [.period]),
        .init(id: "purchaseCount", topic: .spending, suggestion: "How many times did I go to Corner Bean Coffee this month?",
              about: "How many purchases at one store or in one category in a period.", slots: [.thing, .period], optional: [.period]),
        .init(id: "spendAverage", topic: .spending, suggestion: "What do I spend on dining in a typical month?",
              about: "Average monthly spending, in all or on one category or store, over recent months.", slots: [.thing], optional: [.thing]),
        .init(id: "monthCompare", topic: .spending, suggestion: "Did I spend more in November than in October?",
              about: "Spending in one month against another, in all or on one category or store.", slots: [.monthPair, .thing], optional: [.monthPair, .thing]),
        .init(id: "monthRank", topic: .spending, suggestion: "What was my most expensive month this year?",
              about: "This year's months ranked by spending: the highest and lowest month.", slots: []),
        .init(id: "bigPurchases", topic: .spending, suggestion: "Any purchases over 200 dollars this month?",
              about: "Single purchases over a dollar amount in a period.", slots: [.amount, .period], optional: [.period]),
        // Income
        .init(id: "incomeIn", topic: .income, suggestion: "How much money came in last month?",
              about: "Income received (pay and interest) in a period.", slots: [.period], optional: [.period]),
        .init(id: "incomeAverage", topic: .income, suggestion: "What's my average monthly income?",
              about: "Average income per month over recent months, and how it varies by month.", slots: []),
        .init(id: "nextPaycheck", topic: .income, suggestion: "When's my next paycheck?",
              about: "The date and amount of the next expected paycheck.", slots: []),
        .init(id: "cashFlow", topic: .income, suggestion: "How much did I have left after spending last month?",
              about: "Income against spending and what was left, in a period or on average per month over recent months.",
              slots: [.period], optional: [.period]),
        // Balances and net worth
        .init(id: "balance", topic: .accounts, suggestion: "How much is in my checking?",
              about: "The balance of one account or kind of account: checking, savings, cash, a card, an investment account.",
              slots: [.account]),
        .init(id: "allBalances", topic: .accounts, suggestion: "Show all my account balances",
              about: "Every account's balance.", slots: []),
        .init(id: "cardDebt", topic: .accounts, suggestion: "How much do I owe on my cards?",
              about: "Total owed on credit cards, card by card.", slots: []),
        .init(id: "balanceCompare", topic: .accounts, suggestion: "How much more is in savings than checking?",
              about: "Two balances side by side and the difference between them.", slots: [.accounts2]),
        .init(id: "netWorth", topic: .netWorth, suggestion: "What's my net worth?",
              about: "Net worth now, with what it's made of.", slots: []),
        .init(id: "netWorthChange", topic: .netWorth, suggestion: "How has my net worth changed this year?",
              about: "How much net worth went up or down over a span, from what to what.", slots: [.span], optional: [.span]),
        .init(id: "netWorthHigh", topic: .netWorth, suggestion: "What's the highest my net worth has been this year?",
              about: "The highest and lowest net worth over a span.", slots: [.span], optional: [.span]),
        .init(id: "investments", topic: .netWorth, suggestion: "What are my investments worth?",
              about: "Total in investment accounts, the change over the last month, and the biggest holdings.", slots: []),
        // Budget
        .init(id: "budgetLeft", topic: .budget, suggestion: "How much is left in my budget this month?",
              about: "This month's budget plan, spending so far, and what's left to spend.", slots: []),
        .init(id: "budgetCategory", topic: .budget, suggestion: "How's my dining budget doing?",
              about: "One category's budget against what was spent, this month or a past month.", slots: [.thing, .month], optional: [.month]),
        .init(id: "budgetOver", topic: .budget, suggestion: "Which categories am I over budget on?",
              about: "Which categories are over budget or over pace, this month or a past month.", slots: [.month], optional: [.month]),
        .init(id: "budgetProjection", topic: .budget, suggestion: "Where will my spending end up this month?",
              about: "Projected spending for this month at the current pace, against the plan.", slots: []),
        .init(id: "budgetPastMonth", topic: .budget, suggestion: "How did I do against my budget in November?",
              about: "A past month's spending against its budget plan.", slots: [.month]),
        // Bills and subscriptions
        .init(id: "subscriptions", topic: .bills, suggestion: "What subscriptions do I pay for?",
              about: "Every subscription, with the monthly and yearly total.", slots: []),
        .init(id: "recurringOne", topic: .bills, suggestion: "How much is my Streamflix a year?",
              about: "One recurring bill or subscription: what it costs a month and a year, and when it's next due.", slots: [.stream]),
        .init(id: "recurringCompare", topic: .bills, suggestion: "Which costs more, my internet or my phone?",
              about: "Two recurring bills or subscriptions side by side.", slots: [.streams2]),
        .init(id: "billsTotal", topic: .bills, suggestion: "How much are my bills each month?",
              about: "What recurring bills and subscriptions cost per month, bills and subscriptions apart.", slots: []),
        .init(id: "upcoming", topic: .bills, suggestion: "What's due in the next two weeks?",
              about: "Bills and card payments due in the coming days or before a date.", slots: [.window], optional: [.window]),
        .init(id: "cardPayment", topic: .bills, suggestion: "When is my credit card payment due?",
              about: "Upcoming credit card payment amounts and due dates.", slots: []),
        // Planning, never a verdict
        .init(id: "afford", topic: .planning, suggestion: "Could I afford a 300 dollar purchase this month?",
              about: "What a purchase of a dollar amount would leave in this month's budget and in checking.", slots: [.amount]),
        .init(id: "runway", topic: .planning, suggestion: "How long would my savings last?",
              about: "How many months savings, and savings with checking, would last at average spending.", slots: []),
        .init(id: "payFrom", topic: .planning, suggestion: "What would be left in checking after paying rent?",
              about: "An account's balance after paying an amount, a named bill, or a card from it.", slots: [.account]),
    ]
}
